# VENDOR: security-review

Drafted 2026-12-02. Files: `SKILL.md`, `elixir-phoenix.md`, this file,
`LICENSE-upstream.txt`.

## Sources

### getsentry/skills (read in full as text, not executed)

- Repo: https://github.com/getsentry/skills
- Commit: `a582c51ee29d0f35e6ac321340796f77d43da733`
- Paths read: `LICENSE`; `skills/find-bugs/SKILL.md`;
  `skills/security-review/` in full: `SKILL.md`, `SPEC.md`, `LICENSE`,
  `references/` (api-security, authentication, authorization,
  business-logic, cryptography, csrf, data-protection, deserialization,
  error-handling, file-security, injection, logging, misconfiguration,
  modern-threats, ssrf, supply-chain, xss), `languages/javascript.md`,
  `languages/python.md`, `infrastructure/docker.md`.
- Repo licence: Apache License 2.0. Copyright line from LICENSE:
  "Copyright 2025 Functional Software, Inc. dba Sentry". No NOTICE file.
- `skills/security-review/LICENSE` states that the reference material in that
  skill is derived from the OWASP Cheat Sheet Series and licensed CC BY-SA 4.0;
  `skills/security-review/SKILL.md` carries the comment "Reference material
  based on OWASP Cheat Sheet Series (CC BY-SA 4.0)" and its frontmatter
  points `license:` at that CC BY-SA file. So the security-review folder,
  SKILL.md included, is best treated as CC BY-SA 4.0 material, not Apache.

### OWASP Cheat Sheet Series (licence check only)

- Repo: https://github.com/OWASP/CheatSheetSeries, HEAD
  `a35ce33e406f6e7fe9053ea95c9de56b2a7fbdbe`, `LICENSE.md`:
  "Attribution-ShareAlike 4.0 International", SPDX `CC-BY-SA-4.0`.
- No cheat sheet text was read or used directly.

### Primary documentation used for the stack section (fetched 2026-12-02)

- Phoenix security guide: https://phoenix.hexdocs.pm/security.html
- Phoenix.Endpoint (`check_origin`, `check_csrf`, `connect_info`):
  https://phoenix.hexdocs.pm/Phoenix.Endpoint.html
- Phoenix.Socket: https://phoenix.hexdocs.pm/Phoenix.Socket.html
- Phoenix.Channel: https://phoenix.hexdocs.pm/Phoenix.Channel.html
- Phoenix.Token: https://phoenix.hexdocs.pm/Phoenix.Token.html
- Phoenix.Controller (`redirect/2`, `put_secure_browser_headers/2`,
  `send_download/3`): https://phoenix.hexdocs.pm/Phoenix.Controller.html
- Phoenix source for redirect path checks (v1.8.17 is latest release):
  `lib/phoenix/controller.ex` `validate_local_url/1` and `lib/phoenix/url.ex`
  `classify_local_path/1` in phoenixframework/phoenix (default branch, read
  via the GitHub API)
- Plug.CSRFProtection: https://plug.hexdocs.pm/Plug.CSRFProtection.html
- Plug.Session: https://plug.hexdocs.pm/Plug.Session.html
- Plug.Session.COOKIE: https://plug.hexdocs.pm/Plug.Session.COOKIE.html
- Plug.Conn (`put_resp_cookie/4`, `put_resp_header/3`, `read_body/2`):
  https://plug.hexdocs.pm/Plug.Conn.html
- Plug.Parsers: https://plug.hexdocs.pm/Plug.Parsers.html
- Plug.Static: https://plug.hexdocs.pm/Plug.Static.html
- Plug.Crypto (`secure_compare/2`, `non_executable_binary_to_term/2`):
  https://plug-crypto.hexdocs.pm/Plug.Crypto.html
- Ecto.Query.API (`fragment`, `identifier`, `constant`, `splice`, `field`):
  https://ecto.hexdocs.pm/Ecto.Query.API.html
- Ecto.Adapters.SQL (`query/4`): https://ecto-sql.hexdocs.pm/Ecto.Adapters.SQL.html
- Req.Steps (`redirect`, `max_redirects`, `redirect_trusted`):
  https://req.hexdocs.pm/Req.Steps.html
- Jason (`keys:` option): https://jason.hexdocs.pm/Jason.html
- EEF Security WG, Secure Coding and Deployment Hardening:
  https://security.erlef.org/secure_coding_and_deployment_hardening/ and its
  pages `atom_exhaustion`, `serialisation`, `timing_attacks`
- Elm: the package site (package.elm-lang.org, Html.Attributes) renders by
  JavaScript and returned no text, so the claims come from source in
  elm/virtual-dom (`src/VirtualDom.elm`, `src/Elm/Kernel/VirtualDom.js`,
  default branch, identical to tag 1.0.6; guard functions present since tag
  1.0.0; 1.0.6 hardened the regexes and added the `__proto__` guard).

## What was taken

- Nothing verbatim from either upstream file set. No sentence, table, code
  sample or grep pattern was copied.
- Ideas restated in my own words, with my own examples:
  - from security-review/SKILL.md: report on the given scope but research the
    whole codebase; three confidence levels (report, needs verification,
    drop); "server-controlled values are not attacker input"; a findings plus
    needs-verification report shape; framework-mitigated patterns are not
    findings.
  - from find-bugs/SKILL.md: read the whole diff and every changed line; map
    the attack surface per file before checking; say plainly when nothing is
    found; report only, do not change code.
  - from the references (ideas common to the field, restated, no wording):
    IDOR via unscoped lookups, mass assignment, fail-open error paths, SSRF via
    redirects and alternative IP spellings, upload type by content not name,
    tokens in URLs leak, rate limits keyed on the account not only the IP,
    origin checks for WebSockets.
- The Elixir/Phoenix/Ecto/Elm/BEAM material is written from the primary docs
  listed above.

## What was dropped and why

- All Python, JavaScript-framework (React, Vue, Angular, Next.js, Express),
  Java, .NET, PHP, Ruby, GraphQL, LDAP, XPath, XXE, Docker and CI content:
  not this stack.
- Password storage, MFA, crypto algorithm tables, key management, logging
  and retention policy, business-logic checklists, LLM prompt injection,
  DOM clobbering, prototype pollution: either out of scope for a diff review
  on this stack or generic advice that produces low-confidence findings.
- Grep pattern lists: they encourage pattern-matched findings.
- Upstream routing tables to other skills (`django-access-review`,
  `gha-security-review`) and the `allowed-tools` frontmatter: host-specific.
- find-bugs' instruction to run `gh repo view` to find the base branch: host
  specific; the skill says "against its base branch" instead.
- SPEC.md's maintenance instruction to run a validation script: not part of
  the skill's runtime.

## Licence of these files

- Because no upstream wording was copied, the files in this folder are
  original work and can be released under the library's own licence. Ideas
  are not covered by copyright; Apache-2.0 attribution is not strictly
  required for ideas, but credit is given here as a courtesy.
- `LICENSE-upstream.txt` carries the Apache-2.0 text of getsentry/skills in
  case a later edit imports wording from `find-bugs`. If that happens, keep
  this notice with the files and mark the changed files:

  > Portions derived from getsentry/skills (https://github.com/getsentry/skills),
  > commit a582c51ee29d0f35e6ac321340796f77d43da733, Copyright 2025 Functional
  > Software, Inc. dba Sentry, licensed under the Apache License 2.0. Modified.

- OWASP / share-alike decision: nothing OWASP-derived was kept, and nothing
  from `skills/security-review/` was copied, because that folder declares
  CC BY-SA 4.0. If any of that text were kept, CC BY-SA 4.0 section 3(b)
  would require the adapted material (the whole adapted skill file, at
  least) to be released under CC BY-SA 4.0 or a CC-approved compatible
  licence, with attribution to OWASP and the adapter, a link to the licence,
  and a note of changes, and no added terms or technical measures that
  restrict reuse. The library could not then ship that file under a
  permissive licence alone. Rewriting from ideas avoids this. Whether a
  restated checklist of common security ideas is "Adapted Material" is a
  legal judgement; the drafting rule here was: no sentence, example or
  ordering lifted, and the stack section built from primary docs.

## Corrections

Claims in the upstream material that were removed or corrected for this skill:

1. Upstream `modern-threats.md` shows a WebSocket token passed in the URL
   query string as the "SAFE" pattern. Corrected: tokens in URLs leak via
   logs and history; Phoenix verifies a `Phoenix.Token` in `connect/3` (sent
   as a connect param over the socket) with `max_age`, and origin is enforced
   by `check_origin`. https://phoenix.hexdocs.pm/Phoenix.Token.html ,
   https://phoenix.hexdocs.pm/Phoenix.Endpoint.html
2. Upstream `misconfiguration.md` recommends `X-XSS-Protection: 1; mode=block`.
   Dropped: the header list of Phoenix's `put_secure_browser_headers/2` does
   not include it (fetched doc); that current browsers ignore it is general
   knowledge, not checked against a fetched page.
   https://phoenix.hexdocs.pm/Phoenix.Controller.html
3. The brief for this skill named `Html.Attributes.property "innerHTML"` and
   `javascript:` hrefs as Elm risks. Corrected: elm/virtual-dom rewrites
   `innerHTML`/`outerHTML`/`formAction`/`__proto__` property keys to `data-*`
   and blanks `javascript:` and `data:text/html` values for both properties
   and attributes. Remaining risks are ports, plain JS, HTML-rendering
   packages and navigation. Source: `src/VirtualDom.elm` and
   `src/Elm/Kernel/VirtualDom.js` in https://github.com/elm/virtual-dom
4. Generic "SQL injection via string interpolation" applied to Ecto:
   corrected to say interpolating into a `fragment` string fails to compile;
   the live risk is raw SQL via `Ecto.Adapters.SQL.query/4` and input-chosen
   identifiers. https://phoenix.hexdocs.pm/security.html ,
   https://ecto-sql.hexdocs.pm/Ecto.Adapters.SQL.html
5. Generic "header injection" concern: `Plug.Conn.put_resp_header/3` raises on
   CR/LF in values, so it is not flagged by default; only input-chosen header
   names or content types are. https://plug.hexdocs.pm/Plug.Conn.html
6. Generic "open redirect via redirect(param)": Phoenix `redirect(to:)` raises
   on anything not starting with a single `/` or containing unsafe
   characters; only `external:` with input is flagged.
   phoenixframework/phoenix `lib/phoenix/url.ex` `classify_local_path/1`
7. `:erlang.binary_to_term(bin, [:safe])` is not enough: it does not block
   executable terms; use `Plug.Crypto.non_executable_binary_to_term/2` with
   `[:safe]`, and still sign untrusted payloads.
   https://plug-crypto.hexdocs.pm/Plug.Crypto.html ,
   https://phoenix.hexdocs.pm/security.html
8. Upstream `ssrf.md` suggests fixing alternative IP spellings by URL
   unquoting. Not carried: decoding does not normalise decimal, hex or IPv6
   forms; the skill says to check the resolved address or use fixed hosts.
   (Reasoned, no single doc URL.)

## Suspicious upstream content

None found aimed at an agent beyond the skill's subject. Notes:

- `skills/security-review/SKILL.md` frontmatter grants
  `allowed-tools: Read Grep Glob Bash Task` (broad, includes Bash).
- `find-bugs/SKILL.md` runs `git diff $(gh repo view ...)`: a shell command
  with command substitution, harmless but host-specific.
- `SPEC.md` tells maintainers to run
  `uv run skills/skill-writer/scripts/quick_validate.py`; not run, not carried.
- No runtime fetches, hooks, MCP servers or telemetry in the files read.
- The repo also has `.claude/`, `.agents/`, `.claude-plugin/`, `agents/`,
  `AGENTS.md`, `CLAUDE.md` and `warden.toml` at the root; these were not in
  scope and were not read.

## Quality note

Strong: the stack section is specific and checked against primary docs and
source (CSRF and parsers, cookie signing vs encryption, `Phoenix.Token`
readability and `max_age`, `check_origin`/`check_csrf`, per-join and
per-message authorization, Ecto fragment and raw SQL, redirect path checks,
`put_resp_header` CR/LF, atoms, `binary_to_term`, timing, Req redirects,
the Elm runtime's guards). The confidence and report rules keep output short.

Thin: business logic, race conditions and denial of service get one line or
none; no worked examples of a full trace; severity scale is rough; nothing on
Erlang distribution, release hardening or crash dumps (EEF covers these).

A security specialist should double-check:

- The CSRF rule for cookie-authenticated JSON pipelines with `same_site:
  "Lax"` (browser behaviour, sibling subdomains, top-level GET), and whether
  the host's endpoint really parses urlencoded bodies on API routes.
- `Plug.Session.COOKIE` signing-only vs encryption: the doc says it "encrypts
  and signs"; the claim that it only encrypts when `:encryption_salt` is set
  is from the option list, not an explicit sentence.
- `configure_session(renew: true)` and the server-side revocation advice for
  cookie sessions are standard practice but not quoted from a fetched page.
- The `System.cmd/3` leading-dash note and the ETS line are reasoned, not
  documented.
- The Elm guard description should be re-read against the exact
  elm/virtual-dom version the host pins.
- Upload advice (separate origin, `content-disposition`) is general practice;
  confirm against how the host actually serves files.

## Specialist pass (2026-12-02)

Checked against the source of phoenix 1.8.14, plug 1.20.3, plug_crypto 2.2.0,
ecto 3.13.6, req 0.7.4 (a host's dependency checkout, read only) and
elm/virtual-dom 1.0.5 (local package cache) and 1.0.6 (GitHub tag).

- `put_secure_browser_headers/2` defaults confirmed: referrer-policy
  `strict-origin-when-cross-origin`, CSP `base-uri 'self'; frame-ancestors
  'self';`, `x-content-type-options: nosniff`, `x-permitted-cross-domain-policies:
  none` (controller.ex `put_secure_defaults/1`).
- `Plug.CSRFProtection`: unprotected methods HEAD, GET, OPTIONS; non-XHR GET
  for JavaScript refused; docs recommend it for JSON with a session, and
  recommend `delete_csrf_token/0` after sign-in. Corrected the session-renewal
  advice to include `delete_csrf_token/0` (fixation of the CSRF token is the
  live risk with a cookie store).
- `Plug.Session.COOKIE` encrypts only when `:encryption_salt` is set
  (cookie.ex: `%{encryption_salt: nil} -> MessageVerifier.sign`): settled.
- `put_resp_cookie/4`: `http_only` default true, `secure` default true only on
  HTTPS, `same_site` omitted unless given, signed/encrypted cookies one day
  unless `:max_age` (conn.ex docs).
- `Plug.Parsers` default 8 MB (`:length`); `put_resp_header/3` raises
  `InvalidHeaderError` on CR/LF; `send_download/3` `:encode` default true;
  `redirect(to:)` raises unless `Phoenix.URL.classify_local_path/1` returns
  `:ok`.
- Corrected the channel rule: `check_origin` checks only when an `Origin`
  header is present; `check_csrf` (default true) applies only to a session
  loaded through `connect_info` (transport.ex: `not check_csrf or
  csrf_token_valid?`); Phoenix raises if both are off. `check_origin: false`
  is now a finding only when identity comes from the cookie session without
  the CSRF check.
- `Phoenix.Token` `max_age` default 86400 s, overridable on `verify/4`.
- Req: absolute URL bypasses `base_url` (`put_base_url/1` returns early when
  the URL has a scheme); `max_redirects` default 10; credentials only to the
  same host, scheme and port unless `redirect_trusted`.
- Ecto: interpolating into a `fragment` string fails to compile (compiled:
  "to prevent SQL injection attacks, fragment(...) does not allow strings to
  be interpolated as the first argument").
- elm/virtual-dom: 1.0.5 has the `innerHTML`/`outerHTML`/`formAction`,
  `on*`, `script`, `javascript:` and `data:text/html` guards; the `__proto__`
  key, namespaced `script` tags and leading control characters arrive in
  1.0.6. The reference now says which.
- Removed every instruction to run a dependency audit (`mix hex.audit`
  contacts hex.pm): the skill now only asks for the host's named tasks.
- Licence: an 8-word-shingle comparison of SKILL.md and elixir-phoenix.md
  against the pinned getsentry `skills/security-review/SKILL.md`, nine of its
  references (authorization, csrf, ssrf, file-security, deserialization,
  injection, xss, authentication, modern-threats), `find-bugs/SKILL.md`, and
  the OWASP CSRF, SSRF and File Upload cheat sheets at the pinned commit found
  no shared 8-word run. No CC BY-SA wording is present.
- Still unverified: browser SameSite behaviour (from the cookie spec, not run);
  the `System.cmd/3` leading-dash note.

## Review fixes (2026-12-02)

- Description narrowed to a request to security-review or audit a change;
  "not for building a change" added. "Do not edit code" is scoped to the
  review, with one sentence that a builder may use the checklist as a guide.
- elixir-phoenix.md, the elm/virtual-dom claim re-checked: the package's
  release list (package.elm-lang.org releases.json) has 1.0.0 to 1.0.6; the
  kernel diff between 1.0.5 (local package cache) and the 1.0.6 tag adds
  `__proto__` to the renamed keys, `(^|:)script` for namespaced script tags,
  and `[\0-\x20\s]*` before `javascript:` and `data:text/html`. The claim
  stands; no change.
