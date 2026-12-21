# Glide guest observer for Apple silicon

This optional entry point checks a single HTTPS page in a visible, disposable macOS guest. It builds independently of the desktop app. It has no action executor, screen capture, model transport or access to a host browser session. Run the observer only through the launcher. No installed app, service or hook is needed.

## Before running

Use a trusted Mac with hardware virtualization, Xcode command-line tools, Python 3.9+ and a verified Tart 2.43.0 executable. Use a fresh private temporary home with room for the 27 GB download, cache and 50 GB virtual disk. The launcher uses a pinned macOS 26.6.2 image. Inspect the source and guest image before trusting them with any account. Use only a public, non-sensitive URL and exact public heading. Both are command arguments. Never pass credentials or private links.

From the repository root run the offline checks, then one supervised session in a terminal. Replace the example URL and heading with the requested page. Keep the same temporary home for retries only while diagnosing a failed session.

```sh
scripts/precheck.sh
export T=/absolute/path/to/verified/tart
export TART_HOME="$(mktemp -d /private/tmp/glide-home.XXXXXXXX)"
export TART_NO_AUTO_PRUNE=1
python3 -B guest/session.py https://example.org/ 'Example Domain'
```

The launcher creates a random clone, starts Tart with an Ethernet sink and no shared files, USB, audio or clipboard, checks guest identity, binary transfer, digests and routes, then configures only the guest's HTTPS proxy. The guest agent must already be able to run the test with Accessibility. Missing permissions block the run. Never grant host access or alter privacy databases.

For a requested signed-in page use `--login`. Add `--login-host login.example.org` only for each specifically approved authentication dependency. The observer stays off while the user works privately in guest Safari. Return to the exact page in a single tab and type READY in the launching terminal within four minutes. The login bridge stops before a new bridge scoped to the requested hostname starts. Never send login data to the operator. The command verifies a page landmark only. A signed-in status requires a separate unambiguous non-personal landmark unique to that state.

## What the result means

- VIEWED (0) requires exactly one matching heading, a single tab and web area, and agreement of the window AXDocument and web area AXURL on two readings with a stable Safari identity. These are distinct attributes of the same Safari accessibility service. This does not establish gameplay, visual correctness, authentication or success of any transaction.
- MISMATCH (1) means the observed evidence did not match. BLOCKED (2) includes missing AX attributes, overlays, network failures and timeouts. An interrupted or incomplete run never earns credit.
- After launch, Ctrl-C stops the session. The launcher stops the bridge, terminates the VM and deletes only the random clone. REMOVED reports clone cleanup. Verify with `"$T" list`. After a crash or interrupted clone, check the private home for partial resources. Stop only the owned VM before removing its task-only temporary home. Keep shared caches and other VMs intact.

## Limits

Trust the guest OS, guest agent, local operator and system browser. The host opens no listener. Up to eight simultaneous HTTPS tunnels pass through separate guest-agent pipes. Each accepts one exact allowed CONNECT hostname on port 443. DNS runs on the host and every IPv4 answer must be public unicast. Arbitrary guest software, compromised resolvers and malicious local operators are outside this model. TLS stays end-to-end. The proxy cannot inspect paths, methods, redirects within a tunnel, shared-IP HTTP/2 coalescing or SNI. A site can make its own requests or mark items read on load. Never use a URL with known consequential load effects. No page clicks, posts, wallet actions or purchases are supported. Sites needing extra origins, frames, dialogs or unsupported accessibility trees may fail closed.

When the observer returns a recognized diagnostic, the launcher prints its fixed BLOCKED reason followed by the final BLOCKED result. ALERT indicates a guest notification, PREFLIGHT indicates missing virtual hardware, trust or input prerequisites, and L followed by digits identifies a guard in the exact built revision of Observe.swift. Never dismiss a prompt automatically. Start a fresh supervised session after resolving the prerequisite. Guest startup can take several minutes.
