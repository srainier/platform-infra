import pulumi

# Shared SaaS credentials for experiment apps. Each is created once by hand
# (see scripts/setup-saas.md) and stored as config on this stack; apps read the
# `default_*` outputs through their StackReference and use them unless they set
# a value of their own. Like `redis_url`, these are deliberately shared among
# trusted app-owners. None of them is an admin or management credential.
_SECRET_KEYS = (
    "clerk_secret_key",
    "flagsmith_api_key",
    "sentry_dsn",
    "honeycomb_api_key",
)
# Public by design: it is inlined into every frontend bundle.
_PLAIN_KEYS = ("clerk_publishable_key",)


def export_defaults(config: pulumi.Config) -> None:
    # A key that isn't configured is simply not exported, so an app that needs
    # it fails at `pulumi up` with a clear "required output" error.
    for key in _SECRET_KEYS:
        secret = config.get_secret(f"default_{key}")
        if secret is not None:
            pulumi.export(f"default_{key}", secret)
    for key in _PLAIN_KEYS:
        plain = config.get(f"default_{key}")
        if plain:
            pulumi.export(f"default_{key}", plain)
