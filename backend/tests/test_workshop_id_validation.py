"""测试详情路由与下载请求使用一致的 Workshop ID 边界。"""

import pytest


@pytest.mark.anyio
async def test_detail_rejects_non_numeric_workshop_id(client):
    response = await client.get("/api/v1/workshop/items/not-a-number")

    assert response.status_code == 422
    assert "workshop_id" in response.json()["message"]


@pytest.mark.anyio
async def test_detail_rejects_zero_workshop_id(client):
    response = await client.get("/api/v1/workshop/items/0")

    assert response.status_code == 422
    assert "workshop_id" in response.json()["message"]
