"""
元数据代理 — Steam Web API + HTML scraping 双路径。

策略:
  - 如果 WPE_STEAM_API_KEY 已配置 → 使用 IPublishedFileService.QueryFiles (主路径)
  - 如果未配置 → 使用 Steam Community HTML scraping (降级路径)
  - 通过 settings.steam_api_key_configured 自动切换

API:
  - search_workshop(query, sort, cursor, page_size, tags) → SearchResult
  - get_item_detail(workshop_id) → WallpaperItemDetail
  - close_http_client() → 关闭共享 httpx.AsyncClient
"""
import asyncio
from datetime import datetime, timezone
from html import unescape
import re
from typing import Optional, List
from urllib.parse import urlencode

from fastapi import HTTPException
import httpx

from .models import WallpaperItem, WallpaperItemDetail, SearchResult
from .settings import settings

# ── HTML scraping 重试与排序配置 ──

_HTML_RETRY_MAX = 3          # 最大重试次数
_HTML_RETRY_BASE_DELAY = 1.0  # 基础延迟秒数 (指数退避: 1s, 2s, 4s)
_HTML_MAX_LINKS_SCAN = 240    # 单页 HTML 最多扫描的链接数 (每张卡通常 2 个链接)

_HTML_SORT_ALLOWLIST: dict[str, str] = {
    "trend": "trend",
    "popular": "mostsubscribed",
    "recent": "mostrecent",
}


# ── 共享 HTTP 客户端 ──

_http_client: Optional[httpx.AsyncClient] = None
_http_client_ctor: object = None
_http_client_loop: Optional[asyncio.AbstractEventLoop] = None


def _get_http_client() -> httpx.AsyncClient:
    """获取共享的 httpx.AsyncClient；关闭、切换事件循环或测试替身时自动重建。"""
    global _http_client, _http_client_ctor, _http_client_loop
    current_ctor = httpx.AsyncClient
    try:
        current_loop: Optional[asyncio.AbstractEventLoop] = asyncio.get_running_loop()
    except RuntimeError:
        current_loop = None

    if (
        _http_client is None
        or _http_client_ctor is not current_ctor
        or _http_client_loop is not current_loop
        or getattr(_http_client, "is_closed", False)
    ):
        _http_client = current_ctor(timeout=30.0)
        _http_client_ctor = current_ctor
        _http_client_loop = current_loop
    return _http_client


async def close_http_client() -> None:
    """关闭共享 httpx.AsyncClient（由应用 lifespan shutdown 调用）。"""
    global _http_client, _http_client_ctor, _http_client_loop
    client = _http_client
    _http_client = None
    _http_client_ctor = None
    _http_client_loop = None
    if client is not None and not getattr(client, "is_closed", False):
        aclose = getattr(client, "aclose", None)
        if callable(aclose):
            await aclose()


# ── 公共接口 ──

async def search_workshop(
    query: str = "",
    sort: str = "trend",
    cursor: str = "*",
    page_size: int = 24,
    tags: Optional[List[str]] = None,
) -> SearchResult:
    """
    搜索 Workshop 壁纸。

    自动选择 Steam API 或 HTML scraping。
    """
    effective_page_size = max(1, min(page_size, 50))
    if settings.steam_api_key_configured:
        return await _search_via_api(query, sort, cursor, effective_page_size, tags)
    else:
        return await _search_via_html(query, sort, cursor, effective_page_size, tags)


async def get_item_detail(workshop_id: str, *, verify_app: bool = False) -> Optional[WallpaperItemDetail]:
    """获取单个壁纸详情，按用户输入的编号打开时核对所属应用。"""
    if verify_app:
        try:
            return await _detail_via_api(workshop_id)
        except HTTPException:
            item = await _detail_via_html(workshop_id)
            if item is not None and item.consumer_app_id == settings.workshop_app_id:
                return item
            raise
    if settings.steam_api_key_configured:
        return await _detail_via_api(workshop_id)
    else:
        return await _detail_via_html(workshop_id)


# ── Steam Web API 路径 ──

STEAM_API_BASE = "https://api.steampowered.com"
QUERY_FILES_PATH = "/IPublishedFileService/QueryFiles/v1/"
PUBLISHED_FILE_DETAILS_PATH = "/ISteamRemoteStorage/GetPublishedFileDetails/v1/"


async def _search_via_api(
    query: str,
    sort: str,
    cursor: str,
    page_size: int,
    tags: Optional[List[str]],
) -> SearchResult:
    """通过 Steam Web API 搜索。捕获 httpx 异常并阻断异常链，防止 API Key 泄露。"""
    params: dict[str, str | int] = {
        "key": settings.steam_api_key,
        "query_type": _sort_to_query_type(sort),
        "cursor": cursor,
        "numperpage": max(1, min(page_size, 50)),
        "creator_appid": settings.workshop_app_id,
        "appid": settings.depot_app_id,
        "return_vote_data": "true",
        "return_tags": "true",
        "return_previews": "true",
        "return_short_description": "true",
        "return_metadata": "true",
        "return_children": "false",
        "return_kv_tags": "true",
    }

    if query:
        params["search_text"] = query
    if tags:
        mapped_tags = [_map_workshop_tag(tag) for tag in tags if tag and tag.strip()]
        # Steam Web API QueryFiles 要求使用 requiredtags[0], requiredtags[1] 索引参数
        for index, tag in enumerate(mapped_tags):
            params[f"requiredtags[{index}]"] = tag

    try:
        client = _get_http_client()
        resp = await client.get(
            f"{STEAM_API_BASE}{QUERY_FILES_PATH}",
            params=params,  # type: ignore[arg-type]
        )
        resp.raise_for_status()
        data = resp.json()
    except httpx.HTTPStatusError as exc:
        status = exc.response.status_code if exc.response is not None else 502
        raise HTTPException(
            status_code=502,
            detail=f"Steam Web API 返回异常状态 ({status})",
        ) from None
    except (httpx.HTTPError, ValueError):
        raise HTTPException(
            status_code=502,
            detail="Steam Web API 请求失败，请稍后重试",
        ) from None

    response = data.get("response") if isinstance(data, dict) else None
    if not isinstance(response, dict):
        raise HTTPException(status_code=502, detail="无法解析 Steam 搜索响应")
    details = response.get("publishedfiledetails")
    if details is None and str(response.get("total")) == "0":
        details = []
    if not isinstance(details, list):
        raise HTTPException(status_code=502, detail="无法解析 Steam 搜索结果")

    items: List[WallpaperItem] = []
    for pf in details:
        if not isinstance(pf, dict):
            continue
        if pf.get("result") is not None and pf.get("result") != 1:
            continue
        items.append(_parse_api_item(pf))

    next_cursor = str(response.get("next_cursor") or "")
    try:
        total = int(response.get("total") or 0)
    except (TypeError, ValueError):
        total = 0

    return SearchResult(
        items=items,
        next_cursor=next_cursor if next_cursor else None,
        total=max(0, total),
    )


async def _detail_via_api(workshop_id: str) -> Optional[WallpaperItemDetail]:
    """通过 Steam Web API 获取单个壁纸详情。

    QueryFiles 的 child_publishedfileid 表示“查找引用该子项的其它项目”，
    不能用来按 ID 读取当前壁纸；精确详情使用官方的
    ISteamRemoteStorage/GetPublishedFileDetails 接口。
    """
    params = {"itemcount": 1, "publishedfileids[0]": workshop_id}

    try:
        client = _get_http_client()
        resp = await client.post(
            f"{STEAM_API_BASE}{PUBLISHED_FILE_DETAILS_PATH}",
            data=params,
        )
        resp.raise_for_status()
        data = resp.json()
    except httpx.HTTPStatusError as exc:
        status = exc.response.status_code if exc.response is not None else 502
        raise HTTPException(
            status_code=502,
            detail=f"Steam Web API 返回异常状态 ({status})",
        ) from None
    except (httpx.HTTPError, ValueError):
        raise HTTPException(
            status_code=502,
            detail="Steam Web API 请求失败，请稍后重试",
        ) from None

    response = (data.get("response") if isinstance(data, dict) else None) or {}
    if not isinstance(response, dict):
        return None
    files = response.get("publishedfiledetails") or []
    if not isinstance(files, list) or not files or not isinstance(files[0], dict):
        return None

    pf = files[0]
    # 校验条目状态与所属应用，过滤已删除条目或非 Wallpaper Engine 的 Workshop ID
    if pf.get("result") != 1:
        return None
    try:
        consumer_app_id = int(pf.get("consumer_app_id") or 0)
    except (TypeError, ValueError):
        consumer_app_id = 0
    if consumer_app_id != settings.workshop_app_id or str(pf.get("publishedfileid")) != workshop_id:
        return None

    item = _parse_api_item(pf)
    return WallpaperItemDetail(
        consumer_app_id=consumer_app_id,
        workshop_id=item.workshop_id,
        title=item.title,
        author=item.author,
        preview_url=item.preview_url,
        file_size_bytes=item.file_size_bytes,
        tags=item.tags,
        score=item.score,
        wallpaper_type=item.wallpaper_type,
        description=_extract_description(pf),
        created_at=_extract_timestamp(pf),
        updated_at=_extract_timestamp(pf, field="time_updated"),
    )


def _parse_api_item(pf: dict) -> WallpaperItem:
    """将 Steam API 返回的 publishedfile 转为 WallpaperItem。"""
    workshop_id = str(pf.get("publishedfileid") or "")
    title = str(pf.get("title") or "")
    author = _extract_author_name(pf)

    # 详情接口返回 preview_url；QueryFiles 列表接口通常返回 previews 数组。
    preview_url = str(pf.get("preview_url") or "")
    previews = pf.get("previews") or []
    if not preview_url and isinstance(previews, list) and previews and isinstance(previews[0], dict):
        preview_url = str(previews[0].get("url") or "")

    # 文件大小
    raw_size = pf.get("file_size")
    if raw_size is None:
        raw_size = pf.get("file_size_bytes", 0)
    try:
        file_size_bytes = max(0, int(raw_size or 0))
    except (TypeError, ValueError):
        file_size_bytes = 0

    # 标签
    tags: List[str] = []
    for tag in pf.get("tags") or []:
        if not isinstance(tag, dict):
            continue
        tag_name = str(tag.get("tag") or "").strip()
        if tag_name:
            tags.append(tag_name)

    # 评分 (0-1)
    vote_data = pf.get("vote_data") or {}
    if not isinstance(vote_data, dict):
        vote_data = {}
    try:
        score = float(vote_data.get("score") or 0.0)
    except (TypeError, ValueError):
        score = 0.0

    # 壁纸类型推断
    wallpaper_type = _infer_wallpaper_type(tags, title)

    return WallpaperItem(
        workshop_id=workshop_id,
        title=title,
        author=author,
        preview_url=preview_url,
        file_size_bytes=file_size_bytes,
        tags=tags,
        score=score,
        wallpaper_type=wallpaper_type,
    )


def _extract_author_name(pf: dict) -> str:
    """提取作者名 — API 不直接返回, 从 creator 字段获取。"""
    # 某些 response 包含 creator_name
    name = str(pf.get("creator_name") or "").strip()
    if name:
        return name
    # 降级: 用 creator Steam ID
    creator = str(pf.get("creator") or "").strip()
    if creator:
        return f"SteamUser_{creator}"
    return "Unknown"


def _extract_description(pf: dict) -> str:
    """提取描述文本。"""
    desc = str(pf.get("short_description") or "")
    if not desc:
        desc = str(pf.get("description") or "")
    return desc[:2000] if desc else ""


def _extract_timestamp(pf: dict, field: str = "time_created") -> Optional[str]:
    """提取 Unix timestamp 并转为 ISO 字符串。"""
    raw = pf.get(field)
    if raw is None or raw == "":
        return None
    try:
        ts = int(raw)
    except (TypeError, ValueError):
        return None
    if ts <= 0:
        return None
    try:
        return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat()
    except (OSError, OverflowError, ValueError):
        return None


def _sort_to_query_type(sort: str) -> int:
    """将 sort 参数映射到 QueryFiles query_type。"""
    mapping = {
        "trend": 0,       # ranked by vote (trend)
        "popular": 3,     # ranked by unique subscribers (popular)
        "recent": 1,      # ranked by publication date (recent)
    }
    return mapping.get(sort, 0)


def _sort_to_html_browse(sort: str) -> str:
    """将 sort 参数映射到 Steam Workshop HTML 排序白名单值。"""
    return _HTML_SORT_ALLOWLIST.get(sort, "trend")


def _infer_wallpaper_type(tags: List[str], title: str) -> str:
    """从标签和标题推断壁纸类型。"""
    tags_lower = " ".join(tags).lower() + " " + title.lower()
    # 4K describes resolution, not media type; static image Workshop items
    # commonly include it in their title or tags.
    if "video" in tags_lower or "mp4" in tags_lower:
        return "video"
    if "scene" in tags_lower or "3d" in tags_lower or "webgl" in tags_lower:
        return "scene"
    if "web" in tags_lower or "html" in tags_lower:
        return "web"
    if "audio" in tags_lower or "music" in tags_lower or "sound" in tags_lower:
        return "audio"
    return "image"


# ── HTML Scraping 降级路径 ──

STEAM_WORKSHOP_BROWSE = "https://steamcommunity.com/workshop/browse/"
STEAM_SHAREDFILE = "https://steamcommunity.com/sharedfiles/filedetails/"

# Workshop 公开预览只允许使用 Steam 官方 CDN，避免 HTML 中的任意外链
# 被当成应用内预览资源。
_WORKSHOP_PREVIEW_URL_PATTERN = re.compile(
    r"https://(?:[a-z0-9-]+\.)*(?:steamusercontent\.com|steamuserimages-a\.akamaihd\.net)/ugc/[^'\"\s<>]+",
    re.IGNORECASE,
)


async def _fetch_html_with_retry(url: str) -> str:
    """
    带指数退避重试的 HTML 抓取（复用共享 AsyncClient）。

    重试条件: 超时、5xx 响应、连接错误。
    不重试: 4xx 响应；其中 404 直接返回空串以触发上层未找到语义。
    """
    last_error: Optional[str] = None

    for attempt in range(_HTML_RETRY_MAX):
        try:
            client = _get_http_client()
            resp = await client.get(url, follow_redirects=True)
            if resp.status_code == 404:
                return ""
            if 200 <= resp.status_code < 300:
                return resp.text
            if resp.status_code < 500:
                raise HTTPException(status_code=502, detail=f"Steam 社区返回异常状态 ({resp.status_code})")
            # 5xx → 可重试
            last_error = f"HTTP {resp.status_code}"
        except (httpx.TimeoutException, httpx.ConnectError, httpx.ReadError, httpx.HTTPError) as exc:
            # 仅记录异常类名，不携带 URL 或用户输入查询词
            last_error = type(exc).__name__

        if attempt < _HTML_RETRY_MAX - 1:
            delay = _HTML_RETRY_BASE_DELAY * (2 ** attempt)  # 1s, 2s, 4s
            await asyncio.sleep(delay)

    raise HTTPException(
        status_code=502,
        detail=f"Steam 社区页面抓取失败 ({last_error or 'unknown'})",
    ) from None


async def _search_via_html(
    query: str,
    sort: str,
    cursor: str,
    page_size: int,
    tags: Optional[List[str]],
) -> SearchResult:
    """
    通过 Steam Community HTML 页面抓取壁纸列表。

    注意: HTML 卡片不含 rating / file_size / tags,
    返回的 WallpaperItem 这些字段为空。
    """
    page_num = _cursor_to_page(cursor)
    browse_sort = _sort_to_html_browse(sort)
    effective_page_size = max(1, min(page_size, 50))
    params: dict[str, str | int | list[str]] = {
        "appid": settings.workshop_app_id,
        "browsesort": browse_sort,
        "actualsort": browse_sort,
        "section": "readytouseitems",
        "p": page_num,
    }
    if query:
        params["searchtext"] = query
    if tags:
        mapped_tags = [_map_workshop_tag(tag) for tag in tags if tag and tag.strip()]
        if mapped_tags:
            # Steam Workshop 使用重复的 requiredtags[] 参数；保留与客户端
            # 直连路径相同的标签映射，避免后端降级时筛选条件丢失。
            params["requiredtags[]"] = mapped_tags

    url = f"{STEAM_WORKSHOP_BROWSE}?{urlencode(params, doseq=True)}"

    html = await _fetch_html_with_retry(url)

    items = _parse_html_cards(html, page_size=effective_page_size)
    if not items and not _is_explicit_empty_workshop_page(html):
        raise HTTPException(status_code=502, detail="无法解析 Steam Workshop 列表")
    next_page = page_num + 1
    has_more = len(items) >= min(effective_page_size, 20)

    return SearchResult(
        items=items,
        next_cursor=str(next_page) if has_more else None,
        total=0,  # HTML 抓不到总数
    )


def _is_explicit_empty_workshop_page(html: str) -> bool:
    if re.search(r"""class\s*=\s*["'][^"']*\bworkshopBrowseNoItems\b[^"']*["']""", html, re.I):
        return True
    fields = re.sub(r'\\+"', '"', html)
    return re.search(
        r'"result"\s*:\s*1\s*,\s*"current_page"\s*:\s*\d+\s*,\s*"total_pages"\s*:\s*\d+\s*,'
        r'\s*"total_count"\s*:\s*\d+\s*,\s*"results"\s*:\s*\[\s*\]', fields,
    ) is not None


def _map_workshop_tag(tag: str) -> str:
    """将客户端筛选值映射为 Steam Workshop 标签名称。"""
    normalized = tag.strip().lower()
    mapping = {
        "video": "Video",
        "scene": "Scene",
        "image": "Image",
    }
    return mapping.get(normalized, tag.strip())


async def _detail_via_html(workshop_id: str) -> Optional[WallpaperItemDetail]:
    """
    通过 Steam Community 详情页 HTML 抓取单个壁纸详情。
    可获取 description, file_size, 具体 tags；404 或页面缺少标题时返回 None。
    """
    url = f"{STEAM_SHAREDFILE}?id={workshop_id}"

    html = await _fetch_html_with_retry(url)
    if not html:
        return None

    return _parse_html_detail(html, workshop_id)


def _parse_html_cards(html: str, page_size: int = 30) -> List[WallpaperItem]:
    """从 Workshop 列表页 HTML 提取壁纸卡片，按 workshop_id 去重并合并缩略图与标题链接。"""
    limit = max(1, min(page_size, 50))

    # 匹配 filedetails 链接: href="https://steamcommunity.com/sharedfiles/filedetails/?id=NUM..."
    detail_pattern = re.compile(
        r'<a\s+(?:[^>]*\s)?href="(?:https?://steamcommunity\.com)?/sharedfiles/filedetails/\?id=(\d+)(?:&[^"]*)?"[^>]*>(.*?)</a>',
        re.DOTALL,
    )
    # 匹配作者: "By <a href...>AuthorName</a>"
    author_pattern = re.compile(
        r'By\s+<a\s+(?:[^>]*\s)?href="https?://steamcommunity\.com/(?:profiles/\d+|id/[^"]+)/myworkshopfiles/\?appid=\d+"[^>]*>(.*?)</a>',
    )

    details = list(detail_pattern.finditer(html))[:_HTML_MAX_LINKS_SCAN]
    merged: dict[str, dict[str, str]] = {}
    order: list[str] = []

    for index, detail_match in enumerate(details):
        wid = detail_match.group(1)
        title_raw = detail_match.group(2)
        # 从当前卡片链接取到下一条链接，避免图片与作者信息串到其它卡片。
        snippet_start = detail_match.start()
        snippet_end = details[index + 1].start() if index + 1 < len(details) else len(html)
        snippet = html[snippet_start:snippet_end]

        link_title = _plain_text_from_html(title_raw)
        alt_title = ""
        if not link_title:
            alt_match = re.search(r'<img[^>]+alt=["\']([^"\']+)["\']', snippet, re.IGNORECASE)
            if alt_match:
                alt_title = _plain_text_from_html(alt_match.group(1))

        author_match = author_pattern.search(snippet)
        author = _plain_text_from_html(author_match.group(1)) if author_match else ""
        preview = _find_workshop_preview_url(snippet)

        entry = merged.get(wid)
        if entry is None:
            entry = {
                "title": "",
                "alt_title": "",
                "author": "",
                "preview": "",
            }
            merged[wid] = entry
            order.append(wid)

        # Steam 列表页每张卡常见缩略图链接 + 标题链接成对出现：合并双方字段并去重
        if link_title and len(link_title) >= 2 and not entry["title"]:
            entry["title"] = link_title
        elif alt_title and len(alt_title) >= 2 and not entry["alt_title"]:
            entry["alt_title"] = alt_title
        if preview and not entry["preview"]:
            entry["preview"] = preview
        if author and not entry["author"]:
            entry["author"] = author

    items: List[WallpaperItem] = []
    for wid in order:
        entry = merged[wid]
        title = entry["title"] or entry["alt_title"]
        if not title or len(title) < 2:
            continue
        items.append(WallpaperItem(
            workshop_id=wid,
            title=title,
            author=entry["author"] or "Unknown",
            preview_url=entry["preview"],
            file_size_bytes=0,
            tags=[],
            score=0.0,
            wallpaper_type=_infer_wallpaper_type([], title),
        ))
        if len(items) >= limit:
            break

    return items


def _parse_html_detail(html: str, workshop_id: str) -> Optional[WallpaperItemDetail]:
    """从 Steam 详情页 HTML 提取信息；缺少 workshopItemTitle 时返回 None。"""
    # 标题（缺失即视为无效/不存在的条目页）
    title_match = re.search(
        r'<div\s+class="workshopItemTitle"[^>]*>(.*?)</div>',
        html,
        re.DOTALL,
    )
    if not title_match:
        return None
    app_link = re.search(
        r"""href\s*=\s*["'](?:https?://steamcommunity\.com)?/app/(\d+)/workshop/?(?:[?#][^"']*)?["']""",
        html[:title_match.start()], re.I,
    )
    if app_link and app_link[1] != str(settings.workshop_app_id):
        return None
    title = _plain_text_from_html(title_match.group(1))
    if not title:
        return None

    # 描述（解码实体并保留换行结构）
    desc_match = re.search(
        r'<div\s+class="workshopItemDescription"[^>]*>(.*?)</div>',
        html,
        re.DOTALL,
    )
    description = ""
    if desc_match:
        description = _plain_multiline_from_html(desc_match.group(1))[:2000]

    # 作者
    author_match = re.search(
        r'<a\s+(?:[^>]*\s)?href="https?://steamcommunity\.com/(?:profiles/\d+|id/[^"]+)/myworkshopfiles/\?appid=\d+"[^>]*>(.*?)</a>',
        html,
    )
    author = _plain_text_from_html(author_match.group(1)) if author_match else "Unknown"
    if not author:
        author = "Unknown"

    # 预览图
    preview_url = _find_workshop_preview_url(html)

    # 文件大小
    size_match = re.search(r"File\s+Size</div>\s*<div[^>]*>([\d,.]+)\s*(MB|GB|KB|Bytes)?", html, re.IGNORECASE)
    file_size_bytes = 0
    if size_match:
        try:
            num_str = size_match.group(1).replace(",", "")
            num = float(num_str)
            unit = (size_match.group(2) or "MB").upper()
            if unit == "GB":
                num *= 1073741824
            elif unit == "MB":
                num *= 1048576
            elif unit == "KB":
                num *= 1024
            file_size_bytes = int(num)
        except (ValueError, IndexError):
            pass

    # 标签（去标签、解码实体并去重）
    tag_matches = re.findall(
        r'<a\s+href="[^"]*browsesort=[^"]*&(?:amp;)?requiredtags[^"]*"[^>]*>(.*?)</a>',
        html,
        re.DOTALL,
    )
    tags: List[str] = []
    seen_tags: set[str] = set()
    for raw_tag in tag_matches:
        cleaned = _plain_text_from_html(raw_tag)
        if cleaned and cleaned not in seen_tags:
            seen_tags.add(cleaned)
            tags.append(cleaned)
        if len(tags) >= 20:
            break

    return WallpaperItemDetail(
        consumer_app_id=settings.workshop_app_id if app_link else None,
        workshop_id=workshop_id,
        title=title,
        author=author,
        preview_url=preview_url,
        file_size_bytes=file_size_bytes,
        tags=tags,
        score=0.0,
        wallpaper_type=_infer_wallpaper_type(tags, title),
        description=description,
        created_at=None,
        updated_at=None,
    )


def _plain_text_from_html(raw: str) -> str:
    """清理公开 HTML 片段，保留可读文字并解码常见实体。"""
    text = re.sub(r"<br\s*/?>", "\n", raw, flags=re.IGNORECASE)
    text = re.sub(r"<[^>]*>", " ", text)
    text = unescape(text)
    return re.sub(r"\s+", " ", text).strip()


def _plain_multiline_from_html(raw: str) -> str:
    """清理详情描述 HTML，保留换行结构并解码 HTML 实体。"""
    text = re.sub(r"<br\s*/?>", "\n", raw, flags=re.IGNORECASE)
    text = re.sub(r"</p\s*>", "\n", text, flags=re.IGNORECASE)
    text = re.sub(r"<[^>]*>", "", text)
    text = unescape(text)
    lines = [re.sub(r"[ \t]+", " ", line).strip() for line in text.splitlines()]
    return "\n".join(line for line in lines if line).strip()


def _normalize_workshop_asset_url(raw: str) -> str:
    """标准化 Steam 页面内的预览地址。"""
    value = raw.replace(r"\/", "/").replace(r"\u0026", "&")
    value = unescape(value).strip()
    if value.startswith("//"):
        value = "https:" + value
    return value


def _find_workshop_preview_url(html: str) -> str:
    """从属性或 CSS 背景中提取第一个官方 Workshop 预览地址。"""
    attribute_pattern = re.compile(
        r"(?:src|data-src|data-original|srcset)=[\"']([^\"']+)[\"']",
        re.IGNORECASE,
    )
    for match in attribute_pattern.finditer(html):
        # srcset 可能同时包含多个分辨率；只检查每项的 URL 部分。
        for candidate in match.group(1).split(","):
            value = _normalize_workshop_asset_url(candidate.strip().split()[0] if candidate.strip() else "")
            if _WORKSHOP_PREVIEW_URL_PATTERN.fullmatch(value):
                return value

    background_pattern = re.compile(
        r"url\(\s*[\"']?([^\"')\s]+)[\"']?\s*\)",
        re.IGNORECASE,
    )
    for match in background_pattern.finditer(html):
        value = _normalize_workshop_asset_url(match.group(1))
        if _WORKSHOP_PREVIEW_URL_PATTERN.fullmatch(value):
            return value
    return ""


def _cursor_to_page(cursor: str) -> int:
    """将 cursor 字符串转为页码 (HTML scraping 用)。"""
    if not cursor or cursor == "*":
        return 1
    try:
        return max(1, int(cursor))
    except ValueError:
        return 1
