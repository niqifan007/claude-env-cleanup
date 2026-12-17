# Network & Proxy Audit Guide (Read-Only)

Use this guide when the user asks *why* their local environment or proxy may
have exposed an unsupported region, inconsistent IP, or DNS leak. All checks
here are strictly read-only.

## 1. Identify the *Actual* Running Proxy Client First

> **Common pitfall:** Users frequently switch proxy clients (for example,
> leaving an old `mihomo-party` or `clash-verge` config folder behind after
> moving to `Sparkle`, `FlClash`, `v2rayN`, or `sing-box`). Never diagnose
> routing from the first proxy directory you find in AppData or `~/.config`.

1. Inspect running proxy core processes (`mihomo`, `clash`, `sing-box`, `xray`,
   `v2ray`, `hysteria`, `tailscaled`).
2. On Windows, trace `ParentProcessId` via `Win32_Process` and emit **only**
   allowlisted metadata (`Name`, `ProcessId`, `ExecutablePath`) to find the
   parent GUI app.
3. On macOS/Linux, inspect process names and PIDs (`ps -eo pid,ppid,comm`) to
   locate the parent app. **Never** print unfiltered full process command lines
   (`CommandLine` / `ps args`), as CLI flags can embed proxy passwords, API
   secrets, or subscription URLs.
4. Read ONLY the active client's runtime config and **recent routing logs**,
   redacting `password`, `uuid`, `secret`, `token`, `server`, `user:pass@`, and
   subscription URLs before outputting anything.

## 2. Verify Real Routing Logs Before Concluding a Rule Leak

- Inspect the active proxy core's recent logs for `claude`, `anthropic`,
  `claude.ai`, `claude.com`, `claudeusercontent.com`, `statsig`, `sentry`, and
  `stripe`.
- Confirm **which policy group and actual outbound node** handled Claude
  traffic.
- Do not assume the egress IP returned by `ip-api.com` or `ipify.org` is the
  same IP Claude uses—in rule mode, IP-check domains often hit the fallback
  (`MATCH` / `Final`) group while Claude hits an AI-specific group (e.g.,
  `RULE-SET,category-ai-!cn`).

## 3. High-Value Network Checks

1. **IPv4 vs IPv6 consistency**:
   - Check whether IPv4 and IPv6 exit through different countries or ASNs
     (e.g., IPv4 via one node and IPv6 via another or direct ISP).
   - Check proxy `ipv6` and `dns.ipv6` settings for mismatches.
2. **Unsupported regions & fallback splits**:
   - Verify that both the AI rule group **and** auxiliary authentication/payment
     domains (`claude.ai`, `claude.com`, `anthropic.com`,
     `claudeusercontent.com`, `challenges.cloudflare.com`, `stripe.com`,
     `sentry.io`, `statsigapi.net`, `category-ai-!cn`) route consistently to a
     supported region.
   - Watch for cases where main API/web traffic hits a supported region while
     billing or verification endpoints fall through to `MATCH` / `Final` in an
     unsupported region.
3. **Node stability & IP reputation**:
   - Check whether the AI proxy group uses `url-test` / `fallback` /
     `load-balance` (causing mid-session IP/country hopping) vs a single pinned
     node.
   - Note whether the active outbound IP belongs to a heavily shared datacenter
     ASN or hosting pool (`hosting: true`), which commonly carries lower IP
     reputation.
4. **DNS configuration**:
   - Check whether `dns.respect-rules: true` is enabled and non-CN domains
     resolve through remote/encrypted DoH (`cloudflare-dns.com`, `dns.google`)
     rather than solely local ISP/domestic DNS servers.
   - Check for `fake-ip-filter: ["*"]` misconfigurations that disable fake-ip
     globally.
5. **System locale & timezone context**:
   - Note OS timezone and UI locale (`Get-TimeZone`, `Get-WinSystemLocale` on
     Windows; `date +%Z`, `locale` on Unix) as informational context alongside
     network findings.
