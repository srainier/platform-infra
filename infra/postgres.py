import pulumi
import pulumi_digitalocean as do


def create_postgres(
    region: str,
    version: str,
    size: str,
    vpc_id: pulumi.Input[str],
    trusted_app_ids: list[str],
) -> do.DatabaseCluster:
    cluster = do.DatabaseCluster(
        "platform-postgres",
        name="platform-postgres",
        engine="pg",
        version=version,
        size=size,
        region=region,
        node_count=1,
        private_network_uuid=vpc_id,
    )

    # Trusted sources are declarative and exclusive: list every source that may
    # reach the cluster. App Platform apps are NOT VPC members, so each app must
    # be named here by UUID (managed via the trusted_app_ids config). Omitting an
    # app here locks it out on the next `pulumi up`.
    firewall_rules = [
        do.DatabaseFirewallRuleArgs(type="ip_addr", value="10.10.0.0/16"),
    ]
    firewall_rules += [
        do.DatabaseFirewallRuleArgs(type="app", value=app_id) for app_id in trusted_app_ids
    ]
    do.DatabaseFirewall(
        "platform-postgres-firewall",
        cluster_id=cluster.id,
        rules=firewall_rules,
    )

    # No cluster-level connection pool: every app creates its own PgBouncer pool
    # (DO pools are per-database), and a pool reserves backend connections
    # whether or not anything uses it. The 1 GB node has about 22 to hand out.
    return cluster
