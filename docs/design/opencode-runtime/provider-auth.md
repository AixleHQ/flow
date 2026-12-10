# opencode: every provider and how it signs in

Reference for adding opencode V2 as an agent runtime: for every integration opencode 2.4.6
offers, how a person signs in and where the credential ends up. The rows come from the CLI
itself (`opencode api integration.list` against `opencode serve`: 338
integrations) and from its source (`dev` at `1c530063`). The test cases and their results
are in [auth-variants.md](./auth-variants.md); the Variants column names them.

## What holds for every provider

Checked once, the same code for all of them:

- `opencode auth export` prints every stored credential as a JSON array of
  `{id, integrationID, label, active, value}`. `value` is `{type: "key", key, metadata?}`,
  `{type: "oauth", methodID, access, refresh, expires, metadata?}` or
  `{type: "external", methodID, metadata?}`. Form answers (Azure `resourceName`,
  Cloudflare `accountId`/`gatewayId`, Vertex `project`/`location`) travel in `metadata`.
- `opencode auth import <file>` restores that array in a fresh home without a terminal.
  Seven credentials (two Anthropic keys of which one inactive, Azure, Cloudflare AI
  Gateway, Bedrock profile, Vertex ADC, Claude Agent) came back identical, `active`
  flags included.
- The credential store is `~/.local/share/opencode/opencode.db` (SQLite, WAL, plain-text
  JSON in table `credential`, file mode 0600). It also holds sessions, so Flow keeps the
  export, never the database file.
- A stored credential beats an environment variable, and an environment variable beats an
  `apiKey` in the config.
- `opencode auth login --method key` needs a terminal for the key prompt. Unattended
  storage goes through `auth import` or `opencode api integration.connect.key`.
- A wrong key fails the run with `{"type":"error","error":{"type":"provider.auth","status":401}}`;
  an unknown model with `provider.no-route`.
- **OAuth tokens are renewed inside the container only.** opencode refreshes a token that
  expires within five minutes and writes the new one to that container's database, so a
  copy Flow stored before the session is stale afterwards and the export has to be read
  back at cleanup. Whether two sessions can share one credential depends on the provider.
  OpenAI and xAI replace the refresh token but a spent one still renews, and Snowflake
  keeps the same refresh token, so their copies renew on their own. GitLab and the
  OpenCode Console cut every other copy off at each renewal, and so does Snowflake when
  the account's admin requires single-use refresh tokens; reusing a spent token then
  revokes the whole chain (OpenCode, Snowflake). Per provider in
  [auth-variants.md](auth-variants.md).
- An OAuth sign-in attempt ends after 10 minutes unless the vendor sets its own expiry
  (OpenCode's device code: 600 s); an unapproved code ends the login with
  "Authorization expired", and the person has to start again.
- With no credential at all, the `opencode` provider runs its free models
  (`opencode/*-free`) under the key `public`. `OPENCODE_DISABLE_FREE_MODELS` turns that off.

## 1. Providers with their own sign-in

Flow column: **Device** = a code to enter on the vendor's page; **Callback+paste** = the
vendor redirects to `127.0.0.1:<port>` inside the container, which the browser cannot
reach, so the person pastes the address the browser ended on; **External** = opencode
stores only a reference and reads the secret from the container's environment.

| # | Integration | Methods (`--method`) | Sign-in in the auth container | Lifetime and renewal | What a live test needs | Variants |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | `openai` | `key`; `chatgpt-token-sharing` "Sign in with ChatGPT"; `chatgpt-browser` "Codex browser (legacy)"; `chatgpt-headless` "Codex device code (legacy)" | token-sharing: Callback+paste (random port); browser: Callback+paste (`localhost:1455`); headless: Device (`auth.openai.com/codex/device`) | Access 10 days on the Codex methods (O2, O3), 1 hour on token-sharing (O1); renewed by opencode. Every renewal replaces the refresh token, but earlier access tokens keep working and a spent refresh token still renews (checked up to 15 minutes), so copies in several containers can renew on their own. With a ChatGPT credential only the subscription's models show, at cost 0. Token-sharing keeps its host id in opencode's KV, outside the export; renewal does not need it | ChatGPT Plus/Pro; an OpenAI API key | A1, O1–O3 |
| 2 | `github-copilot` | `device` (form: `deploymentType` github.com / enterprise, `enterpriseUrl`) | Device (`github.com/login/device`) | GitHub token stored as both access and refresh, no expiry, never renewed | Copilot subscription | O4, O5, O14 |
| 3 | `xai` | `key`; `device` "SuperGrok Subscription" | Device (`accounts.x.ai/oauth2/device`) | Access 6 hours, renewed by opencode; rotation, but a spent refresh token still renews and logout does not revoke it (O6). Sign-in does not check the plan: without SuperGrok every call fails `provider.internal` "personal-team-blocked:spending-limit … need a Grok subscription" after ~100 s of retries | SuperGrok; an xAI API key | A1, O6 |
| 4 | `opencode` (Zen) | `key` "API key (service account)"; `device` "OpenCode account" | Device (`opencode.ai/console/device`) | Access 30 days, device code 10 min. Renewed by opencode; every renewal replaces both tokens and kills the earlier access tokens, and reusing a spent refresh token revokes the whole chain (O7). A Console sign-in also pulls the org's remote config every 5 min | OpenCode account / service-account key | O7, P3 |
| 5 | `opencode-go` | `key` | Key prompt (shown in the picker only once a Go key exists) | Static | OpenCode Go key | P4 |
| 6 | `gitlab` (GitLab Duo) | `key`; `pkce` (form `instanceUrl`) | Callback+paste (`127.0.0.1:8080`); asks scope `api` (full account access) | 2 h; every renewal revokes the previous access token and spends the refresh token, so one renewal cuts every other copy off (O8). Logout does not revoke at GitLab. Sign-in does not check Duo: without it every call fails `provider.unknown` "Access denied to GitLab AI features" after ~90 s of retries | GitLab with Duo | O8, O9, O15 |
| 7 | `snowflake-cortex` | `key` "Paste PAT or bearer token" (form `account`); `browser` (form `account`, `role`) | Callback+paste | Access 10 min, renewed by opencode; the refresh token stays the same, so copies renew on their own. If the account requires single-use refresh tokens (`OAUTH_SINGLE_USE_REFRESH_TOKENS_REQUIRED` on `SNOWFLAKE$LOCAL_APPLICATION`), every renewal replaces it and revokes the previous access token, and reusing a spent one revokes the whole chain (O10). Logout does not revoke, and no revoke endpoint was found (`/oauth/revoke` 404). `SNOWFLAKE_CORTEX_TOKEN`/`_PAT` override the stored credential | A Snowflake account that is not a trial: on a trial every model fails 403 `003001` | A5, O10, O16 |
| 8 | `digitalocean` | `key`; `browser` | ❌ browser sign-in is an implicit flow to `localhost:1456` with no paste; key only | 30 days, no renewal | DigitalOcean token | O12, O17 |
| 9 | `poe` | `key`; `browser` | Callback+paste; the sign-in issues an API key | Until the issued key expires | Poe account | O11 |
| 10 | `amazon-bedrock` | `key` "Bedrock API key" (also env `AWS_BEARER_TOKEN_BEDROCK`); `aws-profile` external (form `profile`); plus the AWS SDK chain from env (`AWS_PROFILE`, `AWS_ACCESS_KEY_ID`, web identity, container credentials) | Key prompt, or a profile name; the region is never asked or stored (`AWS_REGION`, config `settings.region`, else `us-east-1`) | Bearer key: as issued; a short-term key dies with the session that signed it, and opencode cannot tell (W1, W2). Profile and chain: resolved by the AWS SDK on every request, so a `credential_process` profile (Flow's `aixle-aws-creds`) stays fresh | AWS account with Bedrock model access; Flow AWS role | W1–W13 |
| 11 | `google-vertex` | `key` (Express API key, also env `GOOGLE_VERTEX_API_KEY`); `google-adc` external (form `project`, `location`, default `global`) | Key prompt, or project + location | ADC through `google-auth-library` (`GOOGLE_APPLICATION_CREDENTIALS`, gcloud, workload identity). A raw token only through config `settings.accessToken`, never renewed | GCP project with Vertex AI | G1–G7 |
| 12 | `azure` | `key` (form `resourceName`; env `AZURE_API_KEY`); `azure-cli` external "Microsoft Entra ID (Azure CLI)", offered only when `az` is on the PATH | Key prompt, or `az` sign-in | Key static. Entra: `az account get-access-token` per call, cached until 5 min before expiry. No `DefaultAzureCredential`, so workload identity only through `az login --federated-token` | Azure OpenAI or Foundry resource with a deployment | A5, Z1–Z8 |
| 13 | `claude-agent` | `claude-login` external | Runs Claude Code underneath; opencode stores nothing | Whatever Claude Code's own login does | Legal question (subscription in a third-party tool); not planned | X1 |
| 14 | `cloudflare-ai-gateway` | `key` (form `accountId`, `gatewayId`) | Key prompt | Static | Cloudflare AI Gateway | A5 |
| 15 | `cloudflare-workers-ai` | `key` (form `accountId`) | Key prompt | Static | Cloudflare account | A5 |
| 16 | `databricks` | `key`; `DATABRICKS_HOST` env sets the base URL | Key prompt + env | Static | Databricks workspace | A6 |
| 17 | `modal` | `key`; `settings.baseURL` required | Key prompt + config | Static | Modal deployment | A6 |
| 18 | `sap-ai-core` | `key` offered, but the plugin reads only `AICORE_SERVICE_KEY` or `settings.serviceKey` | Env or config | Static | SAP AI Core service key | A8 |
| 19 | Well-known origin (`opencode auth login https://…`) | `login` command method from the origin's `/.well-known/opencode` manifest (`auth.command`, `auth.env`, optional `config` and `remote_config`) | Runs the manifest's command in the container, so the command must exist in the image; its stdout becomes the key. The origin itself is registered outside the credential store, so a restore needs `wellknown.add` as well as `auth import` | As the command issues it; never renewed. The manifest and remote config are fetched at start and every 10 minutes; a failed fetch keeps the last copy, but a fresh container has none, so the origin must be reachable when the session restores it | A test manifest (can be served locally) | X2 |
| 20 | `google-ai-plan` | `google` OAuth | — | — | Behind a flag that is off in release builds | O13 |
| 21 | Free tier (no sign-in) | none | — | — | Check that `OPENCODE_DISABLE_FREE_MODELS` removes the models | P1, P2 |

## 2. Configured, not signed in

These are not in the sign-in list (except LM Studio's optional key). Their settings live in
`opencode.jsonc` under `providers`, so they are **not** in `auth export`, and Flow has to
keep them apart from the credential.

| Provider | Config | Default endpoint (local environment only) | Variant |
| --- | --- | --- | --- |
| `ollama` | `settings.baseURL` (with `/v1`), optional `apiKey`; models discovered from `/api/tags` | `127.0.0.1:11434` | L1, L2 |
| `openai-compatible` (own id) | `package: "@opencode/ai/providers/openai-compatible"`, `settings.baseURL`, `settings.apiKey` (`{env:…}` works), `models.<id>.capabilities.tools`, `limit` | — | L4 |
| `vllm` | `settings.baseURL`; discovered models start with tools off | `127.0.0.1:8000` | L6 |
| `lmstudio` | `settings.baseURL`; optional key (`LMSTUDIO_API_KEY`) | `127.0.0.1:1234` | L7 |
| `anthropic-compatible` (own id) | Anthropic-compatible package + `settings.baseURL` | — | L5 |

## 3. Key-only providers from the models.dev catalogue (312)

Same code path for all of them: a generic `key` method and an `env` method with the
catalogue's variable names. Swept with a fake key per provider: all 312
imported in one `auth import`, then for each the first model `opencode models` lists and
one `opencode run --format json "hi"` (90 s, silent ones again with 240 s). That proves
storage, routing and error recognition without accounts; "Live" stays ⏳ until someone
has a real key. These are the per-provider results of variant A1 in
[auth-variants.md](./auth-variants.md). Marks: ✅ refused the fake key as expected,
⚠️ answered in a way Flow has to allow for, ❌ provider gone or down, — nothing to test.

Result: 288 answered `provider.auth` (401, 403, one 500), 10 have no chat model or are
local servers, 8 are gone or down, 6 need attention. What Flow has to allow for:

- **Not every wrong key is `provider.auth`.** Google answers 400 `provider.invalid-request`
  ("API key not valid"), Phase 402 `provider.quota`, Vivgrid a 5xx. Flow's auth-error
  detection has to read the message, not only the type.
- **opencode retries provider faults and transport errors** (5xx, 522, connection reset,
  DNS, connection refused) up to about a dozen times over two to four minutes before the
  run fails, each attempt a `{"type":"retry",…}` line (`! retrying (attempt N)` without
  `--format json`, "⚠ Retrying in Ns · attempt N" in the TUI). A step against a dead
  endpoint or a key the vendor rejects with a 5xx looks hung for minutes.
- Some providers need more than a key: Infomaniak (`INFOMANIAK_PRODUCT_ID`), Neon
  (`NEON_AI_GATEWAY_BASE_URL`), watsonx (`WATSONX_AI_PROJECT_ID`), plus Databricks and
  Modal in section 1.

| Integration | Name | Env | Chat models in catalogue | Fake-key sweep | Live |
| --- | --- | --- | --- | --- | --- |
| `302ai` | 302.AI | `302AI_API_KEY` | 124 | ✅ `provider.auth` 401 | ⏳ |
| `fiftyx` | 50X | `FIFTYX_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `abacus` | Abacus | `ABACUS_API_KEY` | 48 | ✅ `provider.auth` 403 | ⏳ |
| `abliteratedllm` | AbliteratedLLM | `ABLITERATEDLLM_API_KEY` | 16 | ✅ `provider.auth` 401 | ⏳ |
| `abliteration-ai` | abliteration.ai | `ABLIT_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `above` | above.dev | `ABOVE_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `adaption` | Adaption | `ADAPTION_API_KEY` | 7 | ✅ `provider.auth` 403 | ⏳ |
| `adzuki` | Adzuki AI | `ADZUKI_API_KEY` | 12 | ✅ `provider.auth` 401 | ⏳ |
| `agentrouter` | AgentRouter | `AGENTROUTER_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `agnes` | Agnes AI | `AGNES_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `aipg` | AI Power Grid | `AIPG_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `aistupidlevel` | AI Stupid Level | `AISTUPIDLEVEL_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `aiand` | ai& | `AIAND_API_KEY` | 12 | ✅ `provider.auth` 401 | ⏳ |
| `ai-router` | AI-ROUTER | `AI_ROUTER_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `aimlapi` | AI/ML API | `AIMLAPI_API_KEY` | 153 | ✅ `provider.auth` 401 | ⏳ |
| `aigrow` | AIGROW | `AIGROW_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `aihubmix` | AIHubMix | `AIHUBMIX_API_KEY` | 139 | ✅ `provider.auth` 401 | ⏳ |
| `ainetcafe` | ainetcafe | `AINETCAFE_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `aixy` | Aixy | `AIXY_API_KEY` | 13 | ✅ `provider.auth` 401 | ⏳ |
| `aki-io` | AKI.IO | `AKI_IO_API_KEY` | 8 | ✅ `provider.auth` 401 | ⏳ |
| `alibaba` | Alibaba | `DASHSCOPE_API_KEY` | 58 | ✅ `provider.auth` 401 | ⏳ |
| `alibaba-cn` | Alibaba (China) | `DASHSCOPE_API_KEY` | 71 | ✅ `provider.auth` 401 | ⏳ |
| `alibaba-coding-plan` | Alibaba Coding Plan | `ALIBABA_CODING_PLAN_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `alibaba-coding-plan-cn` | Alibaba Coding Plan (China) | `ALIBABA_CODING_PLAN_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `alibaba-token-plan` | Alibaba Token Plan | `ALIBABA_TOKEN_PLAN_API_KEY` | 22 | ✅ `provider.auth` 401 | ⏳ |
| `alibaba-token-plan-cn` | Alibaba Token Plan (China) | `ALIBABA_TOKEN_PLAN_API_KEY` | 22 | ✅ `provider.auth` 401 | ⏳ |
| `ambient` | Ambient | `AMBIENT_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `amd` | AMD Token Factory (China) | `AMD_API_KEY` | 11 | ✅ `provider.auth` 401 | ⏳ |
| `amd-tokenlab` | AMD Token Lab (Global) | `AMD_TOKENLAB_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `anonrouter` | AnonRouter | `ANONROUTER_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `anthropic` | Anthropic | `ANTHROPIC_API_KEY` | 16 | ✅ `provider.auth` 401 | ⏳ |
| `anyapi` | AnyAPI | `ANYAPI_API_KEY` | 30 | ✅ `provider.auth` 401 | ⏳ |
| `apiko` | APIKO | `APIKO_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `arcee` | Arcee | `ARCEE_API_KEY` | 11 | ✅ `provider.auth` 401 | ⏳ |
| `liquid` | Architect Inference | `LIQUID_API_KEY` | 8 | ✅ `provider.auth` 401 | ⏳ |
| `atomic-chat` | Atomic Chat | `ATOMIC_CHAT_API_KEY` | 5 | — local server (connection refused) | ⏳ |
| `augure` | Augure | `AUGURE_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `auriko` | Auriko | `AURIKO_API_KEY` | 15 | ✅ `provider.auth` 401 | ⏳ |
| `autarcho` | Autarcho | `AUTARCHO_API_KEY` | 1 | ❌ DNS: `api.autarcho.com` not found | ⏳ |
| `bailing` | Bailing | `BAILING_API_TOKEN` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `baseten` | Baseten | `BASETEN_API_KEY` | 19 | ✅ `provider.auth` 401 | ⏳ |
| `bee` | Bee by HEOSSI | `BEE_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `berget` | Berget.AI | `BERGET_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `blueclaw` | Blue Claw | `BLUECLAW_API_KEY` | 1 | ❌ 530 (origin down), retried | ⏳ |
| `bothub` | Bothub | `BOTHUB_API_KEY` | 8 | ✅ `provider.auth` 401 | ⏳ |
| `boundless` | Boundless | `BOUNDLESS_API_KEY` | 20 | ✅ `provider.auth` 401 | ⏳ |
| `bumo` | Bumo Router | `BUMO_API_KEY` | 20 | ✅ `provider.auth` 401 | ⏳ |
| `butler` | Butler | `BUTLER_API_KEY` | 0 | — no chat models in the catalogue | ⏳ |
| `byteplus` | BytePlus ModelArk | `BYTEPLUS_API_KEY` | 14 | ✅ `provider.auth` 401 | ⏳ |
| `cedarllm` | CedarLLM | `CEDARLLM_API_KEY` | 1 | ❌ 410: shut down | ⏳ |
| `cerebras` | Cerebras | `CEREBRAS_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `hyper` | Charm Hyper | `HYPER_API_KEY` | 20 | ✅ `provider.auth` 401 | ⏳ |
| `cheapaimodel` | cheapaimodel | `CHEAPAIMODEL_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `cheapest-token` | CheapestToken | `CHEAPEST_TOKEN_API_KEY` | 19 | ✅ `provider.auth` 401 | ⏳ |
| `cheapllm` | cheapllm.shop | `CHEAPLLM_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `chutes` | Chutes | `CHUTES_API_KEY` | 27 | ✅ `provider.auth` 401 | ⏳ |
| `claudinio` | Claudinio | `CLAUDINIO_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `cline-pass` | ClinePass | `CLINE_API_KEY` | 19 | ✅ `provider.auth` 401 | ⏳ |
| `cloudcode` | CloudCode.ONE | `CLOUDCODE_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `cloudferro-sherlock` | CloudFerro Sherlock | `CLOUDFERRO_SHERLOCK_API_KEY` | 5 | ✅ `provider.auth` 403 | ⏳ |
| `cohere` | Cohere | `COHERE_API_KEY` | 19 | ✅ `provider.auth` 401 | ⏳ |
| `commandcode` | CommandCode | `CMD_API_KEY` | 90 | ✅ `provider.auth` 401 | ⏳ |
| `concentrate` | Concentrate | `CONCENTRATE_API_KEY` | 160 | ✅ `provider.auth` 401 | ⏳ |
| `confidential-ai` | Confidential AI | `CONFIDENTIAL_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `coralbricks` | CoralBricks | `CORAL_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `wandb` | CoreWeave | `WANDB_API_KEY` | 24 | ✅ `provider.auth` 401 | ⏳ |
| `cortecs` | Cortecs | `CORTECS_API_KEY` | 113 | ✅ `provider.auth` 401 | ⏳ |
| `crossmodel` | CrossModel | `CROSSMODEL_API_KEY` | 76 | ✅ `provider.auth` 401 | ⏳ |
| `crusoe` | Crusoe | `CRUSOE_API_KEY` | 14 | ✅ `provider.auth` 401 | ⏳ |
| `drun` | D.Run (China) | `DRUN_API_KEY` | 3 | ❌ connection reset, retried | ⏳ |
| `daoxe` | DaoXE | `DAOXE_API_KEY` | 9 | ❌ 522 (origin down), retried | ⏳ |
| `decisionmodels` | Decision Models | `DECISIONMODELS_API_KEY` | 0 | — no chat models in the catalogue | ⏳ |
| `deepinfra` | Deep Infra | `DEEPINFRA_API_KEY` | 80 | ✅ `provider.auth` 401 | ⏳ |
| `deepseek` | DeepSeek | `DEEPSEEK_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `llmgateway` | DevPass (LLM Gateway) | `LLMGATEWAY_API_KEY` | 216 | ✅ `provider.auth` 401 | ⏳ |
| `dinference` | DInference | `DINFERENCE_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `dothoosh` | DotHoosh | `DOTHOOSH_API_KEY` | 16 | ✅ `provider.auth` 401 | ⏳ |
| `doubleword` | Doubleword | `DOUBLEWORD_API_KEY` | 17 | ✅ `provider.auth` 403 | ⏳ |
| `ebcloud` | EBCloud | `EBCLOUD_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `echo` | Echo | `ECHO_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `edenai` | Eden AI | `EDENAI_API_KEY` | 256 | ✅ `provider.auth` 401 | ⏳ |
| `elevenlabs` | ElevenLabs | `ELEVENLABS_API_KEY` | 0 | — no chat models in the catalogue | ⏳ |
| `empiriolabs` | EmpirioLabs AI | `EMPIRIOLABS_API_KEY` | 68 | ✅ `provider.auth` 401 | ⏳ |
| `engy` | engy | `ENGY_API_KEY` | 12 | ✅ `provider.auth` 401 | ⏳ |
| `entrim` | Entrim | `ENTRIM_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `evroc` | evroc | `EVROC_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `ezkielyna` | Ezkielyna | `EZKIELYNA_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `fastrouter` | FastRouter | `FASTROUTER_API_KEY` | 44 | ✅ `provider.auth` 401 | ⏳ |
| `fireworks-ai` | Fireworks AI | `FIREWORKS_API_KEY` | 44 | ✅ `provider.auth` 401 | ⏳ |
| `fortytwo` | Fortytwo | `FORTYTWO_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `freemodel` | FreeModel | `FREEMODEL_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `frequency` | Frequency | `FREQUENCY_API_KEY` | 1 | ❌ connection refused | ⏳ |
| `friendli` | Friendli | `FRIENDLI_TOKEN` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `frogbot` | FrogBot | `FROGBOT_API_KEY` | 46 | ✅ `provider.auth` 401 | ⏳ |
| `gisoo` | Gisoo | `GISOO_API_KEY` | 16 | ✅ `provider.auth` 401 | ⏳ |
| `gmicloud` | GMI Cloud | `GMICLOUD_API_KEY` | 17 | ❌ 522 (origin down), retried | ⏳ |
| `google` | Google | `GOOGLE_API_KEY,GOOGLE_GENERATIVE_AI_API_KEY,GEMINI_API_KEY` | 24 | ⚠️ 400 `provider.invalid-request` "API key not valid" (not `provider.auth`) | ⏳ |
| `graphn` | GraphN | `GRAPHN_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `greenpt` | GreenPT | `GREENPT_API_KEY` | 39 | ✅ `provider.auth` 401 | ⏳ |
| `groq` | Groq | `GROQ_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `helicone` | Helicone | `HELICONE_API_KEY` | 89 | ✅ `provider.auth` 401 | ⏳ |
| `hetzner` | Hetzner | `HETZNER_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `hopper` | Hopper | `HOPPER_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `hostinger-router` | Hostinger Router | `HOSTINGER_ROUTER_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `hpc-ai` | HPC-AI | `HPC_AI_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `huawei-maas` | Huawei Cloud MAAS | `MAAS_API_KEY` | 8 | ✅ `provider.auth` 401 | ⏳ |
| `hubris` | Hubris | `HUBRIS_API_KEY` | 16 | ✅ `provider.auth` 401 | ⏳ |
| `huggingface` | Hugging Face | `HF_TOKEN` | 104 | ✅ `provider.auth` 401 | ⏳ |
| `humain` | HUMAIN | `HUMAIN_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `impossibl` | Impossibl | `IMPOSSIBL_API_KEY` | 67 | ✅ `provider.auth` 401 | ⏳ |
| `inception` | Inception | `INCEPTION_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `inceptron` | Inceptron | `INCEPTRON_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `inco` | Inco | `INCO_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `infer` | Infer by Flow7 | `INFER_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `inferall` | InferAll | `INFERALL_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `inference` | Inference | `INFERENCE_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `inferenceapis` | Inference APIs | `INFERENCEAPIS_API_KEY` | 11 | ✅ `provider.auth` 401 | ⏳ |
| `inference-coop` | Inference Cooperative | `INFERENCE_COOP_API_KEY` | 8 | ✅ `provider.auth` 401 | ⏳ |
| `inferris` | Inferris | `INFERRIS_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `infersia` | Infersia | `INFERSIA_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `inferx` | InferX | `INFERX_API_KEY` | 11 | ✅ `provider.auth` 401 | ⏳ |
| `infomaniak` | Infomaniak | `INFOMANIAK_API_KEY,INFOMANIAK_PRODUCT_ID` | 8 | ⚠️ `provider.no-route`: needs `INFOMANIAK_PRODUCT_ID` | ⏳ |
| `io-net` | IO.NET | `IOINTELLIGENCE_API_KEY` | 11 | ✅ `provider.auth` 401 | ⏳ |
| `isoquant` | Isoquant | `ISOQUANT_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `iteracompute` | IteraCompute | `ITERACOMPUTE_API_KEY` | 22 | ✅ `provider.auth` 401 | ⏳ |
| `jalapeno` | Jalapeno Cloud | `JALAPENO_API_KEY` | 17 | ✅ `provider.auth` 401 | ⏳ |
| `jiekou` | Jiekou.AI | `JIEKOU_API_KEY` | 38 | ✅ `provider.auth` 401 | ⏳ |
| `joingonka` | JoinGonka | `JOINGONKA_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `jzstoken` | JZSTOKEN | `JZSTOKEN_API_KEY` | 22 | ✅ `provider.auth` 401 | ⏳ |
| `keln` | Keln | `KELN_API_KEY` | 13 | ✅ `provider.auth` 401 | ⏳ |
| `kenari` | Kenari | `KENARI_API_KEY` | 67 | ✅ `provider.auth` 401 | ⏳ |
| `kilo` | Kilo Gateway | `KILO_API_KEY` | 449 | ✅ `provider.auth` 401 | ⏳ |
| `kimchi` | Kimchi Inference | `KIMCHI_API_KEY` | 12 | ✅ `provider.auth` 401 | ⏳ |
| `kimi-code-plan-global` | Kimi For Coding (kimi.ai) | `KIMI_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `kimi-code-plan-cn` | Kimi For Coding (kimi.com) | `KIMI_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `kitani` | Kitani | `KITANI_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `klavo` | Klavo AI | `KLAVO_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `klokintegration` | klokintegration.se | `KLOKINTEGRATION_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `korouter` | KoRouter | `KOROUTER_API_KEY` | 19 | ✅ `provider.auth` 401 | ⏳ |
| `kosmik` | Kosmik Compute | `KOSMIK_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `kuae-cloud-coding-plan` | KUAE Cloud Coding Plan | `KUAE_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `kunavo` | Kunavo | `KUNAVO_API_KEY` | 19 | ✅ `provider.auth` 401 | ⏳ |
| `lithosai` | LithosAI | `LITHOSAI_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `llmgateway-providers` | LLM Gateway | `LLMGATEWAY_API_KEY` | 512 | ✅ `provider.auth` 401 | ⏳ |
| `llmtr` | LLMTR | `LLMTR_API_KEY` | 23 | ✅ `provider.auth` 401 | ⏳ |
| `logits` | Logits | `LOGITS_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `longcat` | LongCat | `LONGCAT_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `lowrouter` | LowRouter | `LOWROUTER_API_KEY` | 45 | ✅ `provider.auth` 401 | ⏳ |
| `lucidquery` | LucidQuery | `LUCIDQUERY_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `lyceum` | Lyceum | `LYCEUM_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `lynkr` | Lynkr | `LYNKR_API_KEY` | 1 | — local server (connection refused) | ⏳ |
| `mallard` | Mallard AI | `MALLARD_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `meganova` | Meganova | `MEGANOVA_API_KEY` | 18 | ✅ `provider.auth` 401 | ⏳ |
| `melious` | Melious | `MELIOUS_API_KEY` | 8 | ✅ `provider.auth` 401 | ⏳ |
| `meragpt` | meraGPT | `MERAGPT_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `merge-gateway` | Merge Gateway | `MERGE_GATEWAY_API_KEY` | 210 | ✅ `provider.auth` 401 | ⏳ |
| `meta` | Meta | `META_MODEL_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `minimax-cn` | MiniMax (minimax.cn) | `MINIMAX_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `minimax` | MiniMax (minimax.io) | `MINIMAX_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `minimax-cn-coding-plan` | MiniMax Token Plan (minimax.cn) | `MINIMAX_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `minimax-coding-plan` | MiniMax Token Plan (minimax.io) | `MINIMAX_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `mistral` | Mistral | `MISTRAL_API_KEY` | 25 | ✅ `provider.auth` 401 | ⏳ |
| `mixlayer` | Mixlayer | `MIXLAYER_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `moark` | Moark | `MOARK_API_KEY` | 8 | ✅ `provider.auth` 401 | ⏳ |
| `model-oracle-ai` | Model Oracle AI | `MODEL_ORACLE_API_KEY` | 14 | ✅ `provider.auth` 401 | ⏳ |
| `modelis` | Modelis | `MODELIS_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `modelscope` | ModelScope | `MODELSCOPE_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `modular` | Modular | `MODULAR_API_KEY` | 8 | ✅ `provider.auth` 401 | ⏳ |
| `moneo` | Moneo | `MONEO_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `moonshotai` | Moonshot AI | `MOONSHOT_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `moonshotai-cn` | Moonshot AI (China) | `MOONSHOT_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `morph` | Morph | `MORPH_API_KEY` | 14 | ✅ `provider.auth` 401 | ⏳ |
| `munito` | Munito AI | `MUNITO_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `munito-eu` | Munito AI (EU) | `MUNITO_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `nan` | NaN | `NAN_API_KEY` | 11 | ✅ `provider.auth` 401 | ⏳ |
| `nano-gpt` | NanoGPT | `NANO_GPT_API_KEY` | 619 | ✅ `provider.auth` 401 | ⏳ |
| `nearai` | NEAR AI Cloud | `NEARAI_API_KEY` | 55 | ✅ `provider.auth` 401 | ⏳ |
| `nebius` | Nebius Token Factory | `NEBIUS_API_KEY` | 24 | ✅ `provider.auth` 401 | ⏳ |
| `neon` | Neon | `NEON_AI_GATEWAY_TOKEN` | 57 | ⚠️ `provider.no-route`: needs `NEON_AI_GATEWAY_BASE_URL` | ⏳ |
| `neosmith` | NeoSmith | `NEOSMITH_API_KEY` | 4 | ❌ DNS: `router.neosmith.ai` not found | ⏳ |
| `neuralwatt` | Neuralwatt | `NEURALWATT_API_KEY` | 23 | ✅ `provider.auth` 401 | ⏳ |
| `nodecode` | Nodecode | `NODECODE_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `nokeep` | nokeep | `NOKEEP_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `nova` | Nova | `NOVA_API_KEY` | 2 | ✅ `provider.auth` 403 | ⏳ |
| `novita-ai` | Novita AI | `NOVITA_API_KEY` | 71 | ✅ `provider.auth` 401 | ⏳ |
| `nvidia` | Nvidia | `NVIDIA_API_KEY` | 23 | ✅ `provider.auth` 401 (first model `google-paligemma` is not a chat endpoint: 404) | ⏳ |
| `oathbreaker` | Oathbreaker AI | `OATHBREAKER_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `obscurify` | Obscurify.ai | `OBSCURIFY_API_KEY` | 15 | ✅ `provider.auth` 401 | ⏳ |
| `oci` | OCI Generative AI | `OCI_GENAI_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `ofox` | Ofox | `OFOX_API_KEY` | 102 | ✅ `provider.auth` 401 | ⏳ |
| `ollama-cloud` | Ollama Cloud | `OLLAMA_API_KEY` | 30 | ✅ `provider.auth` 401 | ⏳ |
| `openreason` | OpenReason | `OPENREASON_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `openrouter` | OpenRouter | `OPENROUTER_API_KEY` | 357 | ✅ `provider.auth` 401 | ⏳ |
| `opper` | Opper | `OPPER_API_KEY` | 54 | ✅ `provider.auth` 401 | ⏳ |
| `orcarouter` | OrcaRouter | `ORCAROUTER_API_KEY` | 139 | ✅ `provider.auth` 401 | ⏳ |
| `outerlabs` | Outer Labs | `OUTERLABS_API_KEY` | 18 | ✅ `provider.auth` 401 | ⏳ |
| `ovhcloud` | OVHcloud AI Endpoints | `OVHCLOUD_API_KEY` | 19 | ✅ `provider.auth` 403 | ⏳ |
| `paraloncloud` | ParalonCloud | `PARALONCLOUD_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `unbiased` | Pareto by Unbiased | `UNBIASED_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `pareto` | Pareto Inference | `PARETO_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `pendra` | Pendra | `PENDRA_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `perplexity` | Perplexity | `PERPLEXITY_API_KEY` | 4 | — no chat models in the catalogue | ⏳ |
| `perplexity-agent` | Perplexity Agent | `PERPLEXITY_API_KEY` | 52 | ✅ `provider.auth` 401 | ⏳ |
| `phala` | Phala | `PHALA_AI_API_KEY` | 19 | ✅ `provider.auth` 401 | ⏳ |
| `phase` | Phase Router | `PHASE_API_KEY` | 2 | ⚠️ 402 `provider.quota` "payment required" for a wrong key | ⏳ |
| `pioneer` | Pioneer | `PIONEER_API_KEY` | 12 | ✅ `provider.auth` 401 | ⏳ |
| `poolside` | Poolside | `POOLSIDE_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `powerspring` | Powerspring | `POWERSPRING_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `primalabs` | PrimaLabs | `PRIMALABS_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `prime` | Prime Inference | `PRIME_API_KEY` | 78 | ✅ `provider.auth` 401 | ⏳ |
| `privatemode-ai` | Privatemode | `PRIVATEMODE_API_KEY` | 6 | — local proxy (connection refused) | ⏳ |
| `proxystacks` | ProxyStacks Relay | `RELAY_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `qihang-ai` | QiHang | `QIHANG_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `qiniu-ai` | Qiniu | `QINIU_API_KEY` | 44 | ✅ `provider.auth` 401 | ⏳ |
| `qvac` | QVAC | `QVAC_API_KEY` | 8 | — local server (connection refused, retried 10×) | ⏳ |
| `rayline` | Rayline | `RAYLINE_API_KEY` | 2 | ✅ `provider.auth` 401 (slow) | ⏳ |
| `reflection` | Reflection | `REFLECTION_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `refuseless` | Refuseless | `REFUSELESS_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `regolo-ai` | Regolo AI | `REGOLO_API_KEY` | 11 | ✅ `provider.auth` 403 | ⏳ |
| `requesty` | Requesty | `REQUESTY_API_KEY` | 210 | ✅ `provider.auth` 403 | ⏳ |
| `routing-run` | routing.run | `ROUTING_RUN_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `ruapi` | RuAPI | `RUAPI_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `runcrate` | Runcrate | `RUNCRATE_API_KEY` | 11 | ✅ `provider.auth` 401 | ⏳ |
| `runinfra` | RunInfra | `RUNINFRA_GATEWAY_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `sagg` | SAGG | `SAGG_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `sakana` | Sakana AI | `SAKANA_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `salad-cloud` | SaladCloud AI Gateway | `SALAD_CLOUD_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `sambanova` | SambaNova | `SAMBANOVA_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `sandbase` | SandBase | `SANDBASE_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `sarvam` | Sarvam AI | `SARVAM_API_KEY` | 7 | ✅ `provider.auth` 403 | ⏳ |
| `scaleway` | Scaleway | `SCALEWAY_API_KEY` | 14 | ✅ `provider.auth` 403 | ⏳ |
| `scnet-token-plan` | SCNet Token Plan | `SCNET_API_KEY` | 19 | ✅ `provider.auth` 401 | ⏳ |
| `scx-ai` | SCX.ai | `SCX_API_KEY` | 12 | ✅ `provider.auth` 401 | ⏳ |
| `sensenova` | SenseNova (China) | `SENSENOVA_API_KEY` | 6 | ✅ `provider.auth` 401 | ⏳ |
| `siliconflow` | SiliconFlow | `SILICONFLOW_API_KEY` | 57 | ✅ `provider.auth` 401 | ⏳ |
| `siliconflow-cn` | SiliconFlow (China) | `SILICONFLOW_CN_API_KEY` | 39 | ✅ `provider.auth` 401 | ⏳ |
| `sokkan` | SOKKAN Router | `SOKKAN_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `sparrowcodes` | SparrowCodes | `SPARROWCODES_API_KEY` | 19 | ✅ `provider.auth` 401 | ⏳ |
| `stackit` | STACKIT | `STACKIT_API_KEY` | 5 | ✅ `provider.auth` 403 | ⏳ |
| `standardcompute` | Standard Compute | `STANDARDCOMPUTE_API_KEY` | 36 | ✅ `provider.auth` 401 | ⏳ |
| `steadyrouter` | SteadyRouter | `STEADYROUTER_API_KEY` | 19 | ✅ `provider.auth` 401 | ⏳ |
| `stepfun` | StepFun (China) | `STEPFUN_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `stepfun-ai` | StepFun (Global) | `STEPFUN_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `stepfun-step-plan` | StepFun Step Plan (China) | `STEPFUN_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `stepfun-ai-step-plan` | StepFun Step Plan (Global) | `STEPFUN_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `stepping-stone` | stepping stone AG | `STONEY_API_KEY` | 13 | ✅ `provider.auth` 401 | ⏳ |
| `subconscious` | Subconscious | `SUBCONSCIOUS_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `submodel` | submodel | `SUBMODEL_INSTAGEN_ACCESS_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `subq` | SubQ | `SUBQ_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `superbot-gg` | superbot | `SUPERBOT_API_KEY` | 2 | ✅ `provider.auth` 403 | ⏳ |
| `synthetic` | Synthetic | `SYNTHETIC_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `synthorai` | Synthorai | `SYNTHORAI_API_KEY` | 12 | ✅ `provider.auth` 401 | ⏳ |
| `teamorouter` | TeamoRouter | `TEAMOROUTER_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `teapot-router` | Teapot Router | `TEAPOT_ROUTER_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `tencent-coding-plan` | Tencent Coding Plan (China) | `TENCENT_CODING_PLAN_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `tencent-token-plan` | Tencent Token Plan | `TENCENT_TOKEN_PLAN_API_KEY` | 24 | ✅ `provider.auth` 401 | ⏳ |
| `tencent-token-plan-intl` | Tencent Token Plan (International) | `TENCENT_TOKEN_PLAN_API_KEY` | 13 | ✅ `provider.auth` 401 | ⏳ |
| `tencent-tokenhub` | Tencent TokenHub | `TENCENT_TOKENHUB_API_KEY` | 33 | ✅ `provider.auth` 401 | ⏳ |
| `tensorx` | TensorX | `TENSORX_API_KEY` | 25 | ✅ `provider.auth` 401 | ⏳ |
| `tenstorrent` | Tenstorrent | `TENSTORRENT_API_KEY` | 4 | ✅ `provider.auth` 401 | ⏳ |
| `the-grid-ai` | The Grid AI | `THEGRID_API_KEY` | 17 | ✅ `provider.auth` 401 | ⏳ |
| `therouter` | TheRouter | `THEROUTER_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `thinkingmachines` | Thinking Machines | `TINKER_API_KEY` | 40 | ✅ `provider.auth` 401 | ⏳ |
| `tinfoil` | Tinfoil | `TINFOIL_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `toapis` | ToAPIs | `TOAPIS_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `togetherai` | Together AI | `TOGETHER_API_KEY` | 27 | ✅ `provider.auth` 401 | ⏳ |
| `tokenharbor` | Token Harbor | `TOKENHARBOR_API_KEY` | 91 | ✅ `provider.auth` 401 | ⏳ |
| `tokengo` | TokenGo | `TOKENGO_API_KEY` | 13 | ✅ `provider.auth` 401 | ⏳ |
| `tokenify` | Tokenify | `TOKENIFY_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |
| `tokenlab` | TokenLab | `TOKENLAB_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `tokenrouter` | TokenRouter | `TOKENROUTER_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `tokenwatt` | TokenWatt | `TOKENWATT_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `trustedrouter` | TrustedRouter | `TRUSTEDROUTER_API_KEY` | 7 | ✅ `provider.auth` 401 | ⏳ |
| `trustedtokens` | TrustedTokens | `TRUSTEDTOKENS_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `turion` | Turion | `TURION_API_TOKEN` | 0 | — no chat models in the catalogue | ⏳ |
| `typesafe` | TypeSafe | `TYPESAFE_API_KEY,TYPESAFE_AI_API_KEY` | 0 | — no chat models in the catalogue | ⏳ |
| `umans-ai` | Umans AI | `UMANS_AI_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `umans-ai-coding-plan` | Umans AI Coding Plan | `UMANS_AI_CODING_PLAN_API_KEY` | 10 | ✅ `provider.auth` 401 | ⏳ |
| `uncensuredai` | UncensuredAI | `UNCENSURED_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `unorouter` | UnoRouter | `UNOROUTER_API_KEY` | 14 | ✅ `provider.auth` 401 | ⏳ |
| `unrestricted` | Unrestricted | `UNRESTRICTED_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `uplinkswitch` | UplinkSwitch | `UPLINKSWITCH_API_KEY` | 12 | ✅ `provider.auth` 401 | ⏳ |
| `upstage` | Upstage | `UPSTAGE_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `vancine` | Vancine | `VANCINE_API_KEY` | 8 | ✅ `provider.auth` 401 | ⏳ |
| `venice` | Venice AI | `VENICE_API_KEY` | 128 | ✅ `provider.auth` 401 | ⏳ |
| `vercel` | Vercel AI Gateway | `AI_GATEWAY_API_KEY` | 277 | ✅ `provider.auth` 401 | ⏳ |
| `verda` | Verda | `VERDA_INFERENCE_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `vispark` | Vispark | `VISPARK_LAB_API_KEY` | 3 | ✅ `provider.auth` 500 "Failed to verify key" | ⏳ |
| `vivgrid` | Vivgrid | `VIVGRID_API_KEY` | 33 | ⚠️ 5xx "app_secret format error" retried as a provider fault, ends `provider.transport` after ~2 min | ⏳ |
| `volcengine` | Volcengine Ark | `ARK_API_KEY` | 19 | ✅ `provider.auth` 401 | ⏳ |
| `volcengine-coding-plan` | Volcengine Ark Coding Plan | `ARK_CODING_PLAN_API_KEY` | 14 | ✅ `provider.auth` 401 | ⏳ |
| `vultr` | Vultr | `VULTR_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `wafer.ai` | Wafer | `WAFER_API_KEY` | 11 | ✅ `provider.auth` 401 | ⏳ |
| `wallaby` | Wallaby | `WALLABY_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `wally` | Wally | `WALLY_API_KEY` | 9 | ✅ `provider.auth` 401 | ⏳ |
| `watsonx` | watsonx.ai | `WATSONX_AI_APIKEY,WATSONX_AI_PROJECT_ID` | 5 | ⚠️ `provider.unknown`: needs `WATSONX_AI_PROJECT_ID` | ⏳ |
| `watt` | Watt Cloud | `WATT_API_KEY` | 18 | ✅ `provider.auth` 401 | ⏳ |
| `xiaomi` | Xiaomi | `XIAOMI_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `xiaomi-token-plan-cn` | Xiaomi Token Plan (China) | `XIAOMI_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `xiaomi-token-plan-ams` | Xiaomi Token Plan (Europe) | `XIAOMI_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `xiaomi-token-plan-sgp` | Xiaomi Token Plan (Singapore) | `XIAOMI_API_KEY` | 2 | ✅ `provider.auth` 401 | ⏳ |
| `xpersona` | Xpersona | `XPERSONA_API_KEY` | 13 | ✅ `provider.auth` 401 | ⏳ |
| `xxapi` | xxapi | `XXAPI_API_KEY` | 16 | ✅ `provider.auth` 401 | ⏳ |
| `zai` | Z.AI | `ZHIPU_API_KEY` | 25 | ✅ `provider.auth` 401 | ⏳ |
| `zai-coding-plan` | Z.AI Coding Plan | `ZHIPU_API_KEY` | 8 | ✅ `provider.auth` 401 | ⏳ |
| `zeldoc` | Zeldoc | `ZELDOC_API_KEY` | 1 | ✅ `provider.auth` 401 | ⏳ |
| `zenifra` | Zenifra | `ZENIFRA_AI_API_KEY,ZENIFRA_AI_KEY` | 13 | ✅ `provider.auth` 401 | ⏳ |
| `zenmux` | ZenMux | `ZENMUX_API_KEY` | 96 | ✅ `provider.auth` 403 | ⏳ |
| `zerogpu` | ZeroGPU | `ZEROGPU_API_KEY` | 9 | ✅ `provider.auth` 403 | ⏳ |
| `zhipuai` | Zhipu AI | `ZHIPU_API_KEY` | 22 | ✅ `provider.auth` 401 | ⏳ |
| `zhipuai-coding-plan` | Zhipu AI Coding Plan | `ZHIPU_API_KEY` | 3 | ✅ `provider.auth` 401 | ⏳ |
| `zro` | Zro | `ZRO_API_KEY` | 5 | ✅ `provider.auth` 401 | ⏳ |

## 4. Not model providers

Integrations in the same list that serve tools, not models: `exa`, `firecrawl`, `parallel`,
`tavily`, `tinyfish` (web search), and `gnani`, `saygm` (purpose not found in the source
read). Out of scope for the runtime's model access.
