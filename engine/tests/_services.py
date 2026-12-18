"""Service addresses injected into the tests: example.com only, never an address of the build."""

from unittest import mock

TEST_SERVICES = {
    "api": "https://api.example.com",
    "relay": "https://relay.example.com",
    "site": "https://site.example.com",
}
_patches = []


def start(values=None):
    """Configures the services of this process and the module constants derived from them."""
    from engine import services_config, updater
    from engine.sync import kaona_id

    vals = dict(TEST_SERVICES if values is None else values)
    services_config.configure(vals)
    api, relay, site = (vals.get(k, "") for k in ("api", "relay", "site"))
    for target, name, value in (
        (updater, "KAONA_API_UPDATES_URL", api + "/v1/updates/speech/check" if api else ""),
        (updater, "PRIMARY_MANIFEST_URL", relay + "/api/kaona-os/releases/kaona-speech" if relay else ""),
        (kaona_id, "API", api),
        (kaona_id, "APPROVE_PAGE", site.replace("https://", "") + "/id/approve" if site else ""),
    ):
        p = mock.patch.object(target, name, value)
        p.start()
        _patches.append(p)


def stop():
    from engine import services_config

    while _patches:
        _patches.pop().stop()
    services_config.configure(None)
