# Public-IP simulator pilot

Keep the existing loopback gateway on 18443 for invitation-based administrator provisioning and private tests.
Publish only a separate HTTPS edge on TCP 19443. Leave existing 80/443 and all
database, cache, message, mail and model ports alone. This is a synthetic-data
pilot; payment and shipment remain simulated. All existing roles may authenticate on the public edge. Administrative APIs require an admin JWT. Administrator signup remains private. A new public edge starts with rules; the existing pilot can opt into semantic mode below.

## Cloud host setup

From the deployed repository root run `bash /path/to/start-public-ip-pilot.sh <public-ip> /path/to/public-edge.conf`. It verifies memory, ports, the proxy configuration and protected routes before enabling restart. Opening ECS ingress remains a separate step.

Run from the deployed staging checkout. Put the matching public edge config
from the new branch in the staging private directory, not in Git's tracked
deployment credentials. Before any ingress change, confirm the machine has
memory headroom and port 19443 is free. Pull the official `nginx:stable-alpine`
image and record its immutable local image ID before use. Create a separate
leaf certificate with the public IPv4 as an IP SAN and a 90-day expiry, signed by a separate test CA; do not
overwrite the private gateway certificate. Keep the key on the server only.
For this app-distributed pilot, share only the public CA certificate separately and
verify its SHA-256 fingerprint over the authenticated SSH channel. A system-
trusted IP/server certificate is preferable for a wider rollout.

The edge needs two upstreams: the existing `api:8080` on
`mall-e-staging_private` and a container named `mall-public-rules` on that
same network. Launch the latter with base staging Compose files and
`run -d --no-deps --name mall-public-rules api`, without `--use-aliases`,
without the guide overlay, without binding its ports, and explicitly set
`GUIDE_AI_ENABLED=false`. It shares the staging database and session keys
only so buyer tokens from the public login continue to work. The rules
instance is not used for registration, email or any other API routes.

Use the local and private staging networks for the edge container. Create the
container on `mall-e-staging_local` with `0.0.0.0:19443:8443`, read-only
configuration and TLS mounts and a writable tmpfs at `/tmp`; then connect it
to `mall-e-staging_private`. Run `nginx -t` in an equivalent setup after DNS
aliases exist. Do not grant privileged mode or mount the Docker socket. The
edge limits request rate and size and does not log request bodies. Before
opening ECS ingress, verify with the configured certificate and the intended
host name or IP: products 200, admin API without login 401, admin signup 404, and non-API paths 404.
Then allow TCP 19443 only; do not modify SSH or existing services.

## Portable app build

In an isolated build copy edit `app/entry/src/main/ets/online/BackendConfig.ets`:

- Set `BACKEND_ORIGIN` to `https://<public-ip>:19443`, with no path.
- For a system-trusted chain leave `BACKEND_CA_PEM` empty. For this private
  pilot, embed only the verified public CA PEM certificate, never the private key.
- Set `BACKEND_SEMANTIC_ENABLED` to `true` to expose the opt-in checkbox in the public client.

Build the debug HAP, verify the SHA-256 and test on an emulator using another
network without SSH/HDC reverse forwarding. Check buyer login, catalog,
rules-only guide and checkout. Check that admin operations require a valid administrator JWT and admin signup still returns 404. Rebuild
before a bundled certificate expires. This is not a web-browser trust change.
The public-pilot branch includes only its public CA certificate so a second computer can build without SSH. Never commit its private key, signing files, tokens or passwords.

## Demo catalog

Run `python3 delivery/publish-demo-catalog.py --preview` to view fixture
counts without networking. To publish under your own seller account, on the
staging console run the script with `--ca` pointing to the existing private
gateway's public certificate. Credentials are entered locally. The script
checks the account and prompts before changing anything. Identical listed
items are skipped; conflicts are never overwritten. Existing non-fixture
listings and orders are untouched.

Existing pilot: from the server repository root, run ash delivery/update-public-admin.sh delivery/public-edge.conf <public-ip>. It reloads only the public nginx edge and rolls back on failed validation.

## Public semantic guide trial

The public client exposes an opt-in semantic matching checkbox. The buyer
must be signed in. Do not enter personal information. Recognized product
types, budget, category, published status, and stock constrain candidates.
**Lowest price first** can sort semantic matches without disabling the model. Rules are used if semantic matching is
unavailable. The guide sends a search phrase and, when indexing, catalog
content to the configured embedding service. It does not send account
credentials or order data.

For the existing pilot run the following from the deployed server checkout:

```bash
bash delivery/switch-public-guide.sh enable
```

The script changes only the guide location on the existing HTTPS edge. It
retains the IP and global limits (4/minute per IP, 20/minute overall, with
small bursts), keeps the current CA, and checks catalog and unauthenticated
access. It does not expose any service ports. Test one public buyer request
with semantic matching selected and verify that the response says semantic
matching. The unauthenticated smoke check alone does not verify model or
Qdrant success. Monitor provider usage during the test. End the trial with
`bash delivery/switch-public-guide.sh disable`; the same client then falls
back to rules and no API restart is required.
