"""
Steam 用户态占位端点。

策略:
  - 后端不得接收、存储或代理 Steam Cookie/Token。
  - 用户订阅/收藏应优先由客户端本地 WebView 登录态读取或跳转官方页面。
  - 下载授权链路必须另行完成合规设计后再实现。

T-055 已冻结: 旧的 X-Steam-Session 代理方案不再作为实现方向。
"""
from fastapi import APIRouter, HTTPException

router = APIRouter(prefix="/api/v1/steam", tags=["steam"])


@router.get("/profile")
async def get_steam_profile():
    """
    获取 Steam 用户基本信息 (昵称/头像)。

    当前返回 501。
    """
    raise HTTPException(status_code=501, detail="Steam 用户态后端代理已禁用")


@router.get("/subscriptions")
async def get_subscriptions(
    page: int = 1,
    page_size: int = 24,
):
    """
    获取用户已订阅的 Workshop 壁纸列表。

    当前返回 501。
    """
    raise HTTPException(status_code=501, detail="Steam 订阅后端代理已禁用")


@router.get("/favorites")
async def get_favorites(
    page: int = 1,
    page_size: int = 24,
):
    """
    获取用户收藏的 Workshop 壁纸列表。

    当前返回 501。
    """
    raise HTTPException(status_code=501, detail="Steam 收藏后端代理已禁用")


@router.get("/recent")
async def get_recently_viewed(
    page: int = 1,
    page_size: int = 24,
):
    """获取用户最近浏览的 Workshop 壁纸。"""
    raise HTTPException(status_code=501, detail="Steam 最近浏览后端代理已禁用")
