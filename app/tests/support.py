import httpx

FAKE_KEY = "test-key-123456"


def make_upstream(handler):
    """Build an httpx client whose upstream calls go to `handler` instead of the network."""
    return httpx.Client(
        base_url="https://weather.example.test/v1",
        transport=httpx.MockTransport(handler),
    )
