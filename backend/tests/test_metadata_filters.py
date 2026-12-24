"""测试后端 HTML 降级搜索不会丢失类型筛选。"""

import pytest

from app import metadata


@pytest.mark.anyio
async def test_html_search_preserves_required_tags(monkeypatch):
    captured_url = ""

    async def fake_fetch(url: str) -> str:
        nonlocal captured_url
        captured_url = url
        return '<div class="workshopBrowseNoItems"></div>'

    monkeypatch.setattr(metadata, "_fetch_html_with_retry", fake_fetch)

    result = await metadata._search_via_html(
        query="rain",
        sort="trend",
        cursor="*",
        page_size=24,
        tags=["video"],
    )

    assert result.items == []
    assert "searchtext=rain" in captured_url
    assert "requiredtags%5B%5D=Video" in captured_url


def test_resolution_tag_does_not_turn_static_wallpaper_into_video():
    """4K 是分辨率；只有明确的视频信号才应进入视频预览流程。"""
    assert metadata._infer_wallpaper_type(["4K", "Image"], "Sunset") == "image"
    assert metadata._infer_wallpaper_type(["4K", "Video"], "Sunset") == "video"


@pytest.mark.anyio
async def test_api_detail_uses_exact_published_file_endpoint(monkeypatch):
    captured = {}

    class FakeResponse:
        def raise_for_status(self):
            return None

        def json(self):
            return {
                "response": {
                    "publishedfiledetails": [{
                        "result": 1,
                        "consumer_app_id": 431960,
                        "publishedfileid": "123",
                        "title": "Aurora",
                        "creator": "76561198000000000",
                        "preview_url": "https://steamusercontent.com/ugc/123/preview.jpg",
                        "file_size": "4096",
                        "tags": [{"tag": "Image"}],
                    }],
                },
            }

    class FakeClient:
        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, traceback):
            return False

        async def post(self, url, data):
            captured["url"] = url
            captured["data"] = data
            return FakeResponse()

    monkeypatch.setattr(metadata.httpx, "AsyncClient", lambda timeout: FakeClient())
    result = await metadata._detail_via_api("123")

    assert captured["url"].endswith(
        "/ISteamRemoteStorage/GetPublishedFileDetails/v1/"
    )
    assert captured["data"]["itemcount"] == 1
    assert captured["data"]["publishedfileids[0]"] == "123"
    assert result is not None
    assert result.workshop_id == "123"
    assert result.preview_url.endswith("preview.jpg")
    assert result.file_size_bytes == 4096


def test_html_cards_accept_css_preview_and_keep_each_card_local():
    """现代卡片的 CSS 预览应可用，且不能串到下一张卡片。"""
    html = (
        '<a href="/sharedfiles/filedetails/?id=101">Sunset</a>'
        '<div style="background-image:url(\'https://images.steamusercontent.com/ugc/101/css.jpg\')"></div>'
        '<a href="/sharedfiles/filedetails/?id=202">Cloud</a>'
        '<img src="https://steamuserimages-a.akamaihd.net/ugc/202/cloud.jpg" />'
    )

    items = metadata._parse_html_cards(html)

    assert [item.workshop_id for item in items] == ["101", "202"]
    assert items[0].preview_url.endswith("/ugc/101/css.jpg")
    assert items[1].preview_url.endswith("/ugc/202/cloud.jpg")


def test_html_detail_rejects_non_steam_css_preview():
    """详情页不能把任意 CSS 外链暴露为 Workshop 预览。"""
    html = (
        '<div class="workshopItemTitle">Safe Item</div>'
        '<div style="background-image:url(\'https://example.com/preview.jpg\')"></div>'
    )

    detail = metadata._parse_html_detail(html, "303")

    assert detail is not None
    assert detail.preview_url == ""


def test_html_cards_deduplicate_thumbnail_and_title_links_and_respect_page_size():
    """缩略图链接与标题链接成对出现时应合并去重，并遵循 page_size 限制。"""
    html = (
        '<a href="https://steamcommunity.com/sharedfiles/filedetails/?id=101&amp;searchtext=rain">'
        '<img src="https://steamusercontent.com/ugc/101/thumb.jpg" /></a>'
        '<a href="https://steamcommunity.com/sharedfiles/filedetails/?id=101&amp;searchtext=rain">'
        '<div class="workshopItemTitle">Rain &amp; Neon</div></a>'
        'By <a href="https://steamcommunity.com/profiles/12345/myworkshopfiles/?appid=431960">Artist A</a>'
        '<a href="/sharedfiles/filedetails/?id=202"><div class="workshopItemTitle">Forest</div></a>'
    )

    all_items = metadata._parse_html_cards(html, page_size=24)
    assert len(all_items) == 2
    assert all_items[0].workshop_id == "101"
    assert all_items[0].title == "Rain & Neon"
    assert all_items[0].author == "Artist A"
    assert all_items[0].preview_url.endswith("/ugc/101/thumb.jpg")

    limited = metadata._parse_html_cards(html, page_size=1)
    assert [item.workshop_id for item in limited] == ["101"]


def test_html_detail_returns_none_without_title_and_unescapes_entities():
    """缺少 workshopItemTitle 时返回 None；合法页面应解码实体并清理 HTML 标签。"""
    assert metadata._parse_html_detail("<div>There was a problem</div>", "999") is None

    html = (
        '<div class="workshopItemTitle">Night &amp; <b>Stars</b></div>'
        '<div class="workshopItemDescription">Line 1 &lt;ok&gt;<br/>Line 2 &amp; more</div>'
        '<a href="https://steamcommunity.com/profiles/76561198/myworkshopfiles/?appid=431960">A &amp; B</a>'
    )
    detail = metadata._parse_html_detail(html, "404")
    assert detail is not None
    assert detail.title == "Night & Stars"
    assert detail.description == "Line 1 <ok>\nLine 2 & more"
    assert detail.author == "A & B"


@pytest.mark.anyio
async def test_html_search_maps_recent_sort_and_allowlists_unknown(monkeypatch):
    captured_urls = []

    async def fake_fetch(url: str) -> str:
        captured_urls.append(url)
        return '<div class="workshopBrowseNoItems"></div>'

    monkeypatch.setattr(metadata, "_fetch_html_with_retry", fake_fetch)
    await metadata._search_via_html(query="", sort="recent", cursor="*", page_size=10, tags=None)
    await metadata._search_via_html(query="", sort="evil&x=1", cursor="*", page_size=10, tags=None)

    assert "browsesort=mostrecent" in captured_urls[0]
    assert "actualsort=mostrecent" in captured_urls[0]
    assert "browsesort=trend" in captured_urls[1]
    assert "evil" not in captured_urls[1]


@pytest.mark.anyio
async def test_api_search_uses_indexed_tags_and_redacts_api_key_on_error(monkeypatch):
    """Steam API 搜索应使用 requiredtags[i]，且 httpx 异常不得泄露 WPE_STEAM_API_KEY。"""
    from fastapi import HTTPException

    secret_key = "SUPER_SECRET_STEAM_KEY_999"
    monkeypatch.setattr(metadata.settings, "steam_api_key", secret_key)
    captured_params = {}

    class FailingClient:
        async def get(self, url, params):
            captured_params.update(params)
            raise metadata.httpx.ConnectError(f"boom {url}?key={secret_key}")

    monkeypatch.setattr(metadata.httpx, "AsyncClient", lambda timeout: FailingClient())

    with pytest.raises(HTTPException) as exc_info:
        await metadata._search_via_api("", "trend", "*", 24, ["video", "Anime"])

    assert captured_params["requiredtags[0]"] == "Video"
    assert captured_params["requiredtags[1]"] == "Anime"
    assert "requiredtags" not in captured_params
    assert exc_info.value.status_code == 502
    assert secret_key not in str(exc_info.value.detail)
    assert exc_info.value.__cause__ is None


@pytest.mark.anyio
async def test_api_detail_rejects_invalid_result_and_wrong_app(monkeypatch):
    """result != 1 或 consumer_app_id 非 Wallpaper Engine 时应返回 None。"""
    payload = {}

    class FakeResponse:
        def raise_for_status(self):
            return None

        def json(self):
            return {"response": {"publishedfiledetails": [payload]}}

    class FakeClient:
        async def post(self, url, data):
            return FakeResponse()

    monkeypatch.setattr(metadata.httpx, "AsyncClient", lambda timeout: FakeClient())

    payload = {"result": 9, "consumer_app_id": 431960, "publishedfileid": "1"}
    assert await metadata._detail_via_api("1") is None

    payload = {"result": 1, "consumer_app_id": 570, "publishedfileid": "2", "title": "Dota"}
    assert await metadata._detail_via_api("2") is None


@pytest.mark.anyio
@pytest.mark.parametrize("page", ["", "<html>Service temporarily unavailable</html>",
                                  '{"result":0,"current_page":1,"total_pages":0,"total_count":0,"results":[]}'])
async def test_browse_missing_result_is_an_upstream_failure(monkeypatch, page):
    async def fetch(_url):
        return page

    monkeypatch.setattr(metadata, "_fetch_html_with_retry", fetch)
    with pytest.raises(metadata.HTTPException) as failure:
        await metadata._search_via_html("", "trend", "*", 24, None)
    assert failure.value.status_code == 502


@pytest.mark.anyio
@pytest.mark.parametrize("page", [
    '<div class="workshopBrowseNoItems">No entries</div>',
    r'{\"result\":1,\"current_page\":1,\"total_pages\":0,\"total_count\":0,\"results\":[]}',
])
async def test_browse_explicit_empty_page_is_a_success(monkeypatch, page):
    async def fetch(_url):
        return page

    monkeypatch.setattr(metadata, "_fetch_html_with_retry", fetch)
    result = await metadata._search_via_html("", "trend", "*", 24, None)
    assert result.items == [] and result.next_cursor is None


@pytest.mark.anyio
@pytest.mark.parametrize("data,valid", [
    ({}, False), ({"response": {"message": "unavailable"}}, False),
    ({"response": {"total": 1, "publishedfiledetails": {}}}, False),
    ({"response": {"total": 0}}, True), ({"response": {"publishedfiledetails": []}}, True),
])
async def test_steam_search_response_requires_evidence_of_an_empty_list(monkeypatch, data, valid):
    class TestClient:
        async def get(self, url, params):
            return metadata.httpx.Response(200, json=data, request=metadata.httpx.Request("GET", url))

    monkeypatch.setattr(metadata, "_get_http_client", lambda: TestClient())
    if valid:
        assert (await metadata._search_via_api("", "trend", "*", 24, None)).items == []
    else:
        with pytest.raises(metadata.HTTPException) as failure:
            await metadata._search_via_api("", "trend", "*", 24, None)
        assert failure.value.status_code == 502


def test_workshop_detail_scope_uses_navigation_before_author_content():
    title = '<div class="workshopItemTitle">Sample</div>'
    expected = '<a href="https://steamcommunity.com/app/431960/workshop/">Workshop</a>'
    other = '<a href="/app/570/workshop/">Workshop</a>'
    assert metadata._parse_html_detail(other + title + expected, "42") is None
    assert metadata._parse_html_detail(title + expected, "42").consumer_app_id is None
    assert metadata._parse_html_detail(expected + title + other, "42").consumer_app_id == 431960
