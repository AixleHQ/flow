# opencode: every sign-in variant, tested one by one

The test tracker for opencode 2.4.6 sign-in. A variant is one way a credential can reach
the CLI: a provider, a method, and where the secret comes from. Facts about each provider
(methods, lifetimes, what the source says) are in [provider-auth.md](./provider-auth.md);
this file holds the test cases and their results. The one exception is variant A1's
per-provider sweep, which is the table in provider-auth.md §3.

## Stages

Every variant goes through the stages that apply to it, in a container built from
`agent-base-core` with no browser, the way a Flow auth terminal and a session run it.

| Stage | Passes when |
| --- | --- |
| **Sign-in** | The method completes inside the container: a device code approved elsewhere, a callback address pasted back, a key typed, or the secret placed by environment or config. |
| **Restore** | What Flow would keep (the `auth export` JSON, plus any env or config the variant needs) brings the credential back in a fresh container: `opencode auth import`, `opencode auth list`. |
| **Call** | `opencode run --standalone --format json -m <provider/model> "…"` gets an answer from the vendor with the restored credential. |
| **Renewal** | OAuth only. Once the access token has expired, the next call renews it; the new token shows in `auth export`; whether the old refresh token still works (rotation). |
| **Parallel** | OAuth only. Two containers restored from the same export both keep working through a renewal. |

Marks: ✅ passed; 🟡 passed with a fake credential (stored and restored, the vendor
refused it as expected); ▶ the flow starts in the container (code or address shown) but
has not been completed; ⏳ not run; ⏭ not run, because Flow does not use this path;
❌ cannot work in a Flow container; — does not apply.

"Flow keeps" says what Flow would store or supply: **export** = the credential's
`auth export` entry; **env** = a variable set on the session; **config** = a setting in the
session's `opencode.jsonc`; **role** = a Cloud access role, nothing stored.

## Scope

Decided: Flow supports a variant only when the person signs in **inside
opencode itself**, in the auth terminal, and Flow does nothing but keep the result and put
it back into each session. A variant that needs a Flow screen of its own (a form for a key,
a variable, a config setting, a cloud credential file) is out of scope; its tests are not
run (⏭).

| | Variants |
| --- | --- |
| In scope | A1 key at opencode's prompt (all 336 key integrations); A5 key with the form fields opencode asks for; A7 several keys and `auth switch`; O1–O11 OAuth; W1–W2 Bedrock API key; G1 Vertex Express key; Z1–Z2 Azure / Foundry key with resource name; X2 well-known origin (its own login command); P3–P4 OpenCode keys; P1–P2 free models (a Flow policy, not a sign-in); K3–K5 |
| Out of scope (⏭) | A2–A4, A6, A8 (a value opencode does not ask for: env or config). So Databricks, Modal, Infomaniak, Neon, watsonx and SAP AI Core accept a key at sign-in but every run on them fails until that value is set: Flow either hides them or lets the run fail with its error; O14–O17 (tokens from env); W3–W5, W7–W9 (env or `~/.aws` files written outside opencode); G2–G5 (gcloud login, key files, WIF config, token in config); Z3–Z6 (env, config, `az` sign-in outside opencode); L1–L9 (config only; a gateway can still come in through X2); K1–K2 (Flow sets no provider variables); X1 (for legal to assess) |
| Open | W6 and Z7: the role profiles Cloud access already writes into a session, picked in opencode's own `aws-profile` / `azure-cli` method — no new screen, but it needs the profiles in the auth container too. W10–W12, G6, Z8: credentials of the machine a runner stands on, found by the CLI with nothing to sign in |

## A. API keys

The generic `key` method exists on 336 of the 338 integrations (all but `github-copilot`
and `claude-agent`). One code path; the 312 catalogue providers are listed with their sweep
result in [provider-auth.md §3](./provider-auth.md#3-key-only-providers-from-the-modelsdev-catalogue-312).

| ID | Variant | How | Flow keeps | Needs | Sign-in | Restore | Call |
| --- | --- | --- | --- | --- | --- | --- | --- |
| A1 | Key typed at the prompt | `opencode auth login <id> --method key` (needs a terminal) | export | a key per provider | ✅ fake; ✅ real Gemini API key (free tier from AI Studio): stored as `key` only, no `metadata` | ✅ | 🟡 312 providers: 288 refuse with `provider.auth`. Real Gemini key, free tier: 18 models listed (catalogue); `gemma-4-31b-it` answers in 56 s, `gemini-flash-latest` in 268 s, `gemini-3.6-flash` spends its 300 s retrying `provider.internal` 503 "currently experiencing high demand", `gemini-pro-latest` gives nothing in 300 s. The key works; the free tier is too slow for a session |
| A2 | Key from the provider's env variable | e.g. `ANTHROPIC_API_KEY`, nothing stored | env | a key | ⏭ the key is entered in opencode's own sign-in and travels in the export; Flow sets no provider variables | — | ⏭ |
| A3 | Key from config | `providers.<id>.settings.apiKey` = `{env:VAR}` or `{file:path}` | config + env | a key | ✅ (`corp-llm`, L4) | — | ✅ (L4) |
| A4 | Key stored without a terminal | `opencode api integration.connect.key --param integrationID=<id> -d '{"key":…}'` | export | none (fake key) | ⏭ | ⏭ | — |
| A5 | Key with form fields | Azure `resourceName`; Cloudflare AI Gateway `accountId` + `gatewayId`; Workers AI `accountId`; Snowflake `account` | export (fields in `metadata`) | none for storage | ✅ fake, all four | ✅ all four, identical | 🟡 the fields reach the request. Azure 401; Workers AI 401; Cloudflare AI Gateway 404 on `/client/v4/accounts/acc123/…`; Snowflake 404 on `https://a5org-a5acct.snowflakecomputing.com/…`. A wrong account id fails as `provider.invalid-request` 404, not `provider.auth` |
| A6 | Key plus a value the key does not carry | Databricks host; Modal `settings.baseURL`; Infomaniak product id; Neon gateway URL; watsonx project id. The catalogue fills them from env (`DATABRICKS_HOST`, `INFOMANIAK_PRODUCT_ID`, `NEON_AI_GATEWAY_BASE_URL`, `WATSONX_AI_PROJECT_ID`) | export + config | none for the error path | 🟡 fake keys. Without the value: `provider.no-route` "… is required to resolve the provider endpoint" (watsonx: `provider.unknown`, retried). With it in config instead of env: Neon and Infomaniak `settings.baseURL`, watsonx `settings.projectId` reach the vendor. **Databricks does not fit config:** a provider-level `baseURL` applies to every model, so non-Claude models went to `/serving-endpoints/anthropic/v1/chat/completions` instead of `/ai-gateway/mlflow/v1`; only `DATABRICKS_HOST` fills both paths. Modal ⏭ | ✅ | 🟡 Infomaniak 404 on the made-up product; watsonx IAM 400 "Provided API key could not be found" as `provider.unknown`, retried, not `provider.auth` |
| A7 | Two keys for one provider | second `auth login` adds "Anthropic 2" and makes it active; `opencode auth switch` | export (`active` flag) | none | ✅ fake | ✅ both, `active` kept | — |
| A8 | Key with service-specific settings | SAP AI Core reads only `AICORE_SERVICE_KEY` or `settings.serviceKey` | env or config | SAP service key | ⏭ | — | ⏭ |

## O. OAuth sign-in

All ten OAuth methods the release offers. Sign-in shapes checked by starting
each one in a container (▶).

| ID | Provider | Method | Sign-in shape | Needs | Sign-in | Restore | Call | Renewal | Parallel |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| O1 | `openai` | `chatgpt-token-sharing` "Sign in with ChatGPT" | address on `auth.openai.com`, callback to `127.0.0.1:<random>`, paste | ChatGPT Plus/Pro | ✅ ChatGPT subscription: the person approved in the browser, the browser failed to reach `127.0.0.1:<port>`, and pasting that address into the waiting CLI finished it. The first sign-in registers a client of the person's own on OpenAI (`oaiapp_…`). Stored: access is a JWT for 1 hour, refresh `rt.…`, `metadata` = `clientID`, the granted scopes and the email. The host id (`ext_agent_host_id`) and the list of expired clients stay in opencode's KV, outside the export | ✅ import into a fresh container, identical. The host id is not needed: renewal uses `clientID` from the entry. It only matters for signing in again, where a fresh container registers yet another client | ✅ `gpt-6.2-sol` and `gpt-5.6-luna` answer, `cost` 0; 16 models (O3's list minus the `ultrafast` ones), requests go to `api.openai.com/v1` | ✅ renewal forced by importing the entry with a past `expires`: access and refresh both replaced, new access again 1 hour, `metadata` kept. **Rotation**; earlier access tokens keep working until they expire. With a 1-hour access token every session over an hour renews | ✅ as O3: a spent refresh token renewed again within minutes and again 15 minutes later; every branch's newest refresh and every access token issued stayed usable. **Revoke:** `opencode auth logout openai <credential id>` revokes the refresh token at OpenAI (the next renewal fails `provider.auth` "This ChatGPT sign-in has expired or was revoked. Connect again."); without the id it opens an account picker and does nothing in a container. O2/O3 have no revoke in opencode |
| O2 | `openai` | `chatgpt-browser` "Codex browser (legacy)" | callback to `localhost:1455`, paste | ChatGPT Plus/Pro | ✅ approved in the browser, which then failed to reach `localhost:1455`; pasting that address into the waiting CLI finished it. A program on the person's own machine listening on port 1455 (a Codex CLI login) would take the code instead. Stored: as O3 (same Codex client, same code path): access JWT for 10 days, refresh `rt.…`, `metadata.accountID` | ✅ import into a fresh container, identical | ✅ as O3: 20 models, `gpt-6.2-sol` answers, `cost` 0 | ✅ as O3: rotation, new access 10 days, the earlier access token still answers | as O3 |
| O3 | `openai` | `chatgpt-headless` "Codex device code (legacy)" | device code at `auth.openai.com/codex/device` | ChatGPT Plus/Pro | ✅ ChatGPT subscription: code approved on `auth.openai.com`, the container finished on its own. Stored: access is a JWT for 10 days, refresh `rt.…`, `metadata.accountID` = the ChatGPT account id. A code nobody approves ends "Authorization expired" after 10 minutes | ✅ import into a fresh container, identical | ✅ `gpt-6.2-sol` and `gpt-5.6-luna` answer, `cost` 0. With a ChatGPT credential opencode shows only the models the subscription covers (newer than gpt-5.5, no `pro` reasoning), zeroes their cost and sends requests to `chatgpt.com/backend-api/codex` with a `chatgpt-account-id` header | ✅ renewal forced by importing the entry with a past `expires`: access and refresh both replaced, new access again 10 days, `metadata` kept. **Rotation**, but unlike O7 the earlier access tokens keep working until they expire | ✅ no reuse detection seen: within ~90 s of the first renewal the spent refresh token renewed twice more, and 15 minutes later a spent token renewed again; every branch's newest refresh and every access token issued stayed usable. Copies can renew independently (checked up to 15 minutes; longer windows untested) |
| O4 | `github-copilot` | `device`, deployment github.com | device code at `github.com/login/device` | Copilot seat | ✅ Copilot Business seat: code approved on github.com, the container finished on its own. Stored: `access` = `refresh` = the GitHub `gho_` token, `expires` 0, `metadata.apiEndpoint` = the account's Copilot endpoint (`api.business.githubcopilot.com`) | ✅ import into a fresh container, identical | ✅ Claude, GPT, Gemini and MAI models answer. The model list is the catalogue (the same 33 with a fake token), not the account: `gpt-5.4-nano` fails 400 `provider.invalid-request` "not available for integrator \"opencode\"", `grok-4.5` 400 "deprecated". opencode reports a `cost` from catalogue prices though the seat is a subscription | — (no expiry) | ✅ the original and the restored container ran at the same time; both answered, neither changed the stored entry |
| O5 | `github-copilot` | `device`, deployment enterprise (`enterpriseUrl`) | device code on the GHE host | GitHub Enterprise with Copilot | ⏳ | ⏳ | ⏳ | — | ⏳ |
| O6 | `xai` | `device` "SuperGrok Subscription" | device code at `accounts.x.ai/oauth2/device` | SuperGrok | ✅ with a **free** Grok account (no SuperGrok): code approved on `accounts.x.ai` 12 minutes after it was issued (xAI sets the code's lifetime, here longer than opencode's 10-minute default), the container finished on its own. Stored: access JWT for 6 hours (scope `grok-cli:access api:access`), refresh (86 chars), no `metadata`. Nothing at sign-in checks the subscription | ✅ import into a fresh container, identical; 7 models listed | ❌ without a subscription every model fails `provider.internal` "personal-team-blocked:spending-limit: … You have run out of credits or need a Grok subscription", and opencode retries it for ~100 s before giving up. Flow has to read this as "no subscription", not a transient error. With SuperGrok ⏳ | ✅ renewal forced by importing the entry with a past `expires`: access and refresh both replaced, new access again 6 hours. Rotation, but a spent refresh token still renews (as O1–O3). **Revoke does not take:** `opencode auth logout xai <credential id>` removed the local entry, yet the refresh token it held renewed again right after | ✅ copies renew independently (spent refresh reused within minutes; longer windows untested) |
| O7 | `opencode` | `device` "OpenCode account" | device code at `opencode.ai/console/device` | OpenCode account | ✅ Personal workspace with no balance: code approved in the Console, the container finished on its own. Stored: access `st_…` for 30 days, a separate refresh `rt_…`, `metadata` with the Console server, account, email and org. An unapproved code ends "Authorization expired" | ✅ import into a fresh container, identical | ✅ with no balance the account offers only the free models (12 `*-free` + `big-pickle`), and none at all under `OPENCODE_DISABLE_FREE_MODELS=1`. A free model under the account does use the account: once the token was revoked it failed "Reconnect OpenCode Console to continue" | ✅ renewal forced by importing the entry with a past `expires`: access and refresh both replaced, new access again 30 days. **Rotation, and more:** the old refresh token is dead afterwards (`provider.auth` "Reconnect OpenCode Console to continue"), and so is every earlier access token, even unexpired ones | ❌ checked again on a fresh sign-in: a new refresh token works in any container (renewed twice in a row in two different containers). But a renewal in one container cuts every other copy off at once (401 on their next call), and **one attempt with an already-used refresh token revokes the refresh of the whole chain**, including the newest one; the current access token keeps working until it expires. So one stale session that renews signs the person out everywhere within 30 days. Flow has to own the renewal: renew centrally well before expiry and hand each session an access token that outlives it, so no container ever renews |
| O8 | `gitlab` | `pkce`, gitlab.com | callback to `127.0.0.1:8080`, paste | GitLab Duo | ✅ with a gitlab.com account **without Duo**: the CLI asks the instance URL (default gitlab.com), the person authorizes in the browser, the browser fails to reach `127.0.0.1:8080`, and pasting that address finishes it. opencode asks for scope `api`, full read and write on the person's GitLab account. Stored: access and refresh (64 chars each), access for 2 hours, `metadata` = `instanceUrl` and `clientID`. Nothing at sign-in checks Duo | ✅ import into a fresh container, identical; 25 `duo-chat-*` models listed | ❌ without Duo every model fails `provider.unknown` "Access denied to GitLab AI features (https://gitlab.com). This may indicate that: (1) GitLab Duo is not enabled on this instance, (2) Your account does not have access to AI features, …" after 10 retries (~90 s). With Duo ⏳ | ✅ renewal forced by importing the entry with a past `expires`: access and refresh both replaced, new access 2 hours. **Strict rotation:** the previous access token is revoked at once (its next call fails `provider.unknown` "GitLab API key is missing" after the retries, as in K5), and a spent refresh token fails at once with `provider.auth` "The provided authorization grant is invalid, … The GitLab refresh token was revoked, expired, or issued to a different OAuth application". Reusing a spent token does not revoke the newest one. **Revoke:** `opencode auth logout gitlab <credential id>` removed the local entry but left the refresh token alive (it renewed afterwards); a direct `POST /oauth/revoke` with the same token did revoke it (access 401, refresh 400) | ❌ one renewal cuts every other copy off (its access token is revoked and its refresh token is spent). With a 2-hour access token Flow cannot hand a session a token that outlives it, so a GitLab session longer than 2 hours needs Flow to renew centrally and get the new token into the running container |
| O9 | `gitlab` | `pkce`, self-managed (`instanceUrl`, `GITLAB_OAUTH_CLIENT_ID`) | as O8 on the instance | self-managed GitLab with Duo | ⏳ | ⏳ | ⏳ | ⏳ | ⏳ |
| O10 | `snowflake-cortex` | `browser` (`account`, `role`) | callback to `127.0.0.1:<random>`, paste | Snowflake account, not a trial | ✅ Snowflake 30-day trial (AWS `ap-southeast-3`): the CLI asks the account (`ORG-ACCOUNT`) and an optional role, the person approves on `<account>.snowflakecomputing.com`, the browser fails to reach `127.0.0.1:<port>`, and pasting that address finishes it. With the role left empty Snowflake uses the user's default role, here `ACCOUNTADMIN` (token scope `refresh_token session:role:ACCOUNTADMIN`); the built-in `SNOWFLAKE$LOCAL_APPLICATION` integration did not block it. Stored: access JWT for 10 minutes, an opaque refresh `ver:…`, `metadata.account` | ✅ import into a fresh container, identical; 25 models listed (the catalogue: Claude, OpenAI, Gemini, DeepSeek, Mistral, Llama) | ❌ on a trial every model fails in 1 s, without retries, with `provider.auth` 403 `003001` "This account is not allowed to access this endpoint. Please contact Snowflake support." (some ids get "Model not authorized for this endpoint"), on `/api/v2/cortex/v1/chat/completions` and `/api/v2/cortex/inference:complete` alike, also after granting `SNOWFLAKE.CORTEX_REST_API_USER`; SQL `AI_COMPLETE` answers "not available for trial accounts". The token is valid here (a bad one gets 401 `390303` "Invalid OAuth access token"), so Flow has to read this 403 as "the account cannot use Cortex", not as a sign-in failure. With a paid account ⏳ | ✅ renewal forced by importing the entry with a past `expires`: new access 10 minutes, **the refresh token stays the same**, `metadata` kept. An access token that expired before the stored `expires` gets 401 "OAuth access token expired"; opencode renews once and retries, and the run goes on. A broken refresh token fails at once with `provider.auth` `invalid_grant` "The provided grant or refresh token is invalid." **Account setting:** with `OAUTH_SINGLE_USE_REFRESH_TOKENS_REQUIRED = TRUE` on `SNOWFLAKE$LOCAL_APPLICATION` (an admin can set it) every renewal replaces the refresh token and revokes the previous access token at once (401 `390303`) | ✅ by default: one refresh token renewed in three containers, and each copy kept working. **Revoke:** `opencode auth logout snowflake-cortex <credential id>` removed the local entry but another copy renewed afterwards, and Snowflake has no revoke endpoint for this client (`/oauth/revoke` 404). ❌ with single-use refresh tokens: as O7, one renewal with a spent refresh token revokes the whole chain (the newest copy then fails `invalid_grant`), while the current access token lives out its 10 minutes. A stale copy whose access token was revoked fails in 1 s as `unknown`, not `provider.auth`: "Snowflake token request failed (400): … invalid_grant". With 10-minute access tokens Flow cannot hand a session a token that outlives it, so on such an account it has to renew centrally and get the new token into the running container |
| O11 | `poe` | `browser` | callback to `127.0.0.1:<random>`, paste; issues an API key | Poe account | ▶ (deferred: Poe sign-up asks for a phone number). From the source: scope `apikey:create`; Poe issues an API key, stored as `oauth` with `access` = the key, empty `refresh`, `expires` from `api_key_expires_in` or none | ⏳ | ⏳ | — | — |
| O12 | `digitalocean` | `browser` | implicit flow to `localhost:1456`, no paste | — | ❌ cannot finish in a container | — | — | — | — |
| O13 | `google-ai-plan` | `google` | — | — | — (flag off in release builds) | — | — | — | — |

### Tokens supplied by environment instead of OAuth

| ID | Variant | How | Flow keeps | Needs | Sign-in | Call |
| --- | --- | --- | --- | --- | --- | --- |
| O14 | Copilot from a GitHub token | `COPILOT_GITHUB_TOKEN` (could reuse the token Flow already stores for `copilot_cli`) | env | Copilot seat | ⏭ | ⏭ |
| O15 | GitLab personal token | `GITLAB_TOKEN` (+ `GITLAB_INSTANCE_URL`) | env | GitLab Duo | ⏭ | ⏭ |
| O16 | Snowflake PAT | `SNOWFLAKE_CORTEX_PAT` / `SNOWFLAKE_CORTEX_TOKEN` (overrides a stored credential) | env | Snowflake | ⏭ | ⏭ |
| O17 | DigitalOcean token | `DIGITALOCEAN_ACCESS_TOKEN` or the key method | env or export | DigitalOcean | ⏭ | ⏭ |

## W. Amazon Bedrock

| ID | Variant | How | Flow keeps | Needs | Sign-in | Restore | Call |
| --- | --- | --- | --- | --- | --- | --- | --- |
| W1 | Bedrock API key, long-term | key method "Bedrock API key" | export | IAM user Bedrock key | ✅ a test account: IAM user with `AmazonBedrockLimitedAccess` and a 1-day service-specific credential (`ABSK…`, 148 chars) typed at the prompt. Stored: `key` only, no `metadata`; the prompt asks no region | ✅ import into a fresh container, identical | ✅ `us.amazon.nova-micro-v1:0` and `us.anthropic.claude-haiku-4-5-…` answer. The region comes from `AWS_REGION` / `AWS_DEFAULT_REGION` or config `settings.region`, else `us-east-1`; a profile of another geography (`eu.…` from `us-east-1`) fails 400 `provider.invalid-request` "The provided model identifier is invalid". The model list is the catalogue (172), not the account. Credential set inactive in IAM: the next call fails at once with `provider.auth` 403 "Authentication failed: Please make sure your API Key is valid." |
| W2 | Bedrock API key, short-term (≤12 h) | same method | export | console-generated key | ✅ key made with `aws-bedrock-token-generator` from an assumed-role session (`bedrock-api-key-…`, 1568 chars, a presigned URL that says 12 h). Stored as W1 | ✅ import into a fresh container, identical | ✅ Nova and Claude answer, as W1. The key cannot outlive the session that signed it (here 1 h, though it says 12 h): once that session expired the next call failed at once with `provider.auth` 403 "Authentication failed: Please make sure your API Key is valid.", and the entry still showed as stored. opencode knows no expiry for a key, so Flow has to track it if it accepts short-term keys at all |
| W3 | Bearer key from env | `AWS_BEARER_TOKEN_BEDROCK` | env | a Bedrock key | ⏭ | — | ⏭ |
| W4 | Profile with static keys | `aws-profile` → `~/.aws/credentials` | export + file | IAM access keys | 🟡 profile name stored | ✅ (reference) | ⏭ |
| W5 | SSO profile | `aws-profile` → `sso_session`, token cache in `~/.aws/sso/cache` | export + files | Identity Center access | ⏭ | ⏭ | ⏭ (8 h session) |
| W6 | `credential_process` profile (Flow's `aixle-aws-creds`) | `aws-profile` → profile whose `credential_process` asks Flow | export + role | Flow AWS role with Bedrock access | ⏳ | ⏳ | ⏳ |
| W7 | Assume-role profile | `aws-profile` → `role_arn` + `source_profile` | export + files | role to assume | ⏭ | ⏭ | ⏭ |
| W8 | Static keys in env | `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` / `AWS_SESSION_TOKEN` | env | keys | ⏭ | — | ⏭ |
| W9 | `AWS_PROFILE` without a stored credential | provider activates from the variable | env + files | a profile | ⏭ | — | ⏭ |
| W10 | Web identity (IRSA) | `AWS_WEB_IDENTITY_TOKEN_FILE` + `AWS_ROLE_ARN` | env | EKS service account or a token file | ⏳ | — | ⏳ |
| W11 | Container credentials (ECS, EKS Pod Identity) | `AWS_CONTAINER_CREDENTIALS_FULL_URI` | env | ECS/EKS | ⏳ | — | ⏳ |
| W12 | Instance role (IMDS) | nothing set, EC2 metadata | — | runner on EC2 | ⏳ | — | ⏳ |
| W13 | Region and inference profiles | `AWS_REGION` / settings `region`; `us.`/`eu.`/`global.` profile ids | config or env | any working variant above | ⏳ | — | ⏳ |

## G. Google Vertex

| ID | Variant | How | Flow keeps | Needs | Sign-in | Restore | Call |
| --- | --- | --- | --- | --- | --- | --- | --- |
| G1 | Express API key | key method "API key" or `GOOGLE_VERTEX_API_KEY` (used only with no project/location) | export or env | Vertex Express key | ⏳ deferred: Express without billing is offered only to a @gmail.com account new to Google Cloud; an account that already has a project is asked to link billing | ⏳ | ⏳ |
| G2 | ADC from a gcloud user login | `google-adc` + `gcloud auth application-default login` (`authorized_user` file) | export + file | GCP project with Vertex AI | 🟡 project/location stored | ✅ (reference) | ⏭ |
| G3 | ADC from a service-account key | `google-adc` + `GOOGLE_APPLICATION_CREDENTIALS` = SA JSON | export + file | SA key | ⏭ | ⏭ | ⏭ |
| G4 | ADC from workload identity federation | `google-adc` + `external_account` JSON against Flow's issuer (rejected for Cloud access, google-integration.md §6.4) | export + file | WIF pool trusting Flow | ⏭ | ⏭ | ⏭ |
| G5 | Access token in config | `providers.google-vertex.settings.accessToken` from `aixle-google-token` (1 h, never renewed) | config + role | Flow Google role | ⏭ | — | ⏭ (expiry mid-session) |
| G6 | GKE workload identity | metadata server | — | runner on GKE | ⏳ | — | ⏳ |
| G7 | Location and model families | `global` / `us` / `eu` / a region; Gemini vs Anthropic models on Vertex | config | any working variant above | ⏳ | — | ⏳ |

## Z. Azure

| ID | Variant | How | Flow keeps | Needs | Sign-in | Restore | Call |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Z1 | Azure OpenAI key + resource name | key method, form `resourceName` | export | Azure OpenAI resource + deployment | 🟡 (live call deferred: the test Entra tenant has no subscription or billing account, and creating one needs a card) | ✅ | ⏳ |
| Z2 | Foundry key (`*.services.ai.azure.com`, incl. Anthropic models) | key method, `resourceName` or `baseURL` | export (+ config) | Foundry resource | ⏳ deferred with Z1 | ⏳ | ⏳ |
| Z3 | Key and resource from env | `AZURE_API_KEY` + `AZURE_RESOURCE_NAME` | env | as Z1 | ⏭ | — | ⏭ |
| Z4 | Custom endpoint | `settings.baseURL` (API Management, private endpoint) | config | gateway | ⏭ | — | ⏭ |
| Z5 | Entra, user sign-in | `azure-cli` + `az login --use-device-code` (needs `az` in the image) | export + `~/.azure` | Entra user with access | ⏭ | ⏭ | ⏭ |
| Z6 | Entra, service principal secret | `azure-cli` + `az login --service-principal -p <secret>` | export + `~/.azure` | app registration | ⏭ | ⏭ | ⏭ |
| Z7 | Entra, federated token (Flow's Azure role) | `azure-cli` + `az login --service-principal --federated-token` from `aixle-azure-token` | role | Flow Azure role | ⏳ | — | ⏳ |
| Z8 | Entra, managed identity | `azure-cli` + `az login --identity` | — | runner on Azure | ⏳ | — | ⏳ |

## X. Other external and discovered sign-ins

| ID | Variant | How | Flow keeps | Needs | Sign-in | Restore | Call |
| --- | --- | --- | --- | --- | --- | --- | --- |
| X1 | Claude Agent | `claude-agent` `claude-login`: runs Claude Code underneath with its own login | — | for legal to assess; not planned | 🟡 reference stored | ✅ (reference) | — |
| X2 | Well-known origin | `opencode auth login https://<origin>`: manifest at `/.well-known/opencode`, its `auth.command` output becomes the key | export + `wellknown.add` per origin | a test manifest served locally | ✅ test origin with `auth.command` + `remote_config`: the command ran in the container with no prompt, its output was stored as the key (`integrationID` = the origin URL) and sent as `{env:WK_TOKEN}` to the remote config and to the gateway | ✅ with one extra step: `auth import` alone brings the key back but not the origin (the list of origins lives in opencode's KV, outside the export), so `auth list` and `models` show nothing and a run fails `provider.no-route`. `opencode api experimental.integration.wellknown.add -d '{"url":"<integrationID>"}'` for each credential whose `integrationID` is a URL restores it without running the command again | ✅ provider from the remote config answered through the gateway |

## L. Local and self-hosted servers (config only)

Not in `auth export`: Flow has to keep these settings itself.

| ID | Variant | How | Flow keeps | Needs | Setup | Call |
| --- | --- | --- | --- | --- | --- | --- |
| L1 | Ollama, open | `providers.ollama.settings.baseURL` | config | Ollama | ✅ | ✅ `qwen2.5:0.5b` |
| L2 | Ollama behind a key | same + `settings.apiKey` | config + env | Ollama behind an auth proxy | ⏭ | ⏭ |
| L3 | Ollama Cloud | catalogue key `OLLAMA_API_KEY` | export | Ollama Cloud key | 🟡 sweep | ⏭ |
| L4 | OpenAI-compatible server | own provider id, `package: "@opencode/ai/providers/openai-compatible"`, `baseURL`, `apiKey: "{env:…}"`, `models.<id>.capabilities.tools` | config + env | any OpenAI-compatible server | ✅ | ✅ |
| L5 | Anthropic-compatible server | own provider id, Anthropic-compatible package, `baseURL` | config + env | e.g. a LiteLLM proxy | ⏭ | ⏭ |
| L6 | vLLM | `providers.vllm.settings.baseURL`; discovered models start with tools off | config | vLLM server | ⏭ | ⏭ |
| L7 | LM Studio | `providers.lmstudio.settings.baseURL`, optional key | config (+ export) | LM Studio | ⏭ | ⏭ |
| L8 | Gateway with header auth | `providers.<id>.headers` (e.g. `x-api-key`) | config + env | a gateway | ⏭ | ⏭ |
| L9 | Gateway with mutual TLS | `settings.tls.cert` / `key` / `passphrase` | config + files | a gateway with client certificates | ⏭ | ⏭ |

## P. OpenCode's own access

| ID | Variant | How | Flow keeps | Needs | Result |
| --- | --- | --- | --- | --- | --- |
| P1 | Free models with no sign-in | provider key `public`, models `opencode/*-free` | — | nothing | ✅ 12 models answer |
| P2 | Free models switched off | `OPENCODE_DISABLE_FREE_MODELS=1` | env | nothing | ✅ none listed, a run fails `provider.no-route` |
| P3 | OpenCode service-account key | `opencode` key method "API key (service account)" | export | OpenCode Console org | ⏳ |
| P4 | OpenCode Go | `opencode-go` key | export | Go subscription | ⏳ |

## K. Precedence and restrictions

| ID | Case | Expected (from source) | Result |
| --- | --- | --- | --- |
| K1 | Stored credential and env variable for the same provider | the stored, active credential wins | ⏭ |
| K2 | Env variable and config `apiKey` | the env variable wins; config keys are dropped once any connection resolves | ⏭ |
| K3 | Several providers restored together | `opencode models` lists the models of every one of them | ✅ (fake keys: 312 providers in one import) |
| K4 | Managed policy denies a provider or a sign-in | `integration.connect` / `provider.use` deny removes it from login and from `models` | ✅ `policies` in `/etc/opencode/opencode.jsonc` (root-owned), with a user config trying to allow the same things: the system file wins. `integration.connect` deny: `auth login databricks` / `claude-agent` fail "Integration not found", the stored credential drops out of `auth list`, **but its models stay usable**; adding `integration.use` deny removes them. `provider.use` deny `anthropic`: models gone, a run fails `provider.no-route`. `integration.use` deny `opencode` (the signed-out resource; a signed-in account is `opencode#<account>`): free models gone, a second way to do P2. Denied credentials stay in `auth export` |
| K5 | An expired or revoked stored OAuth token | the run fails with `provider.auth`, not a hang | 🟡 fake OAuth entries for six providers. **Expired** (renewal with a dead refresh token): all fail in 1–2 s with no retries, `provider.auth` for OpenAI, xAI (`invalid_grant`), GitLab, OpenCode ("Reconnect OpenCode Console to continue"), Snowflake. The entry stays in the store unchanged. **Revoked** (unexpired, the vendor rejects the access token): Copilot `provider.auth` 401 in 2 s (a token not shaped like `gho_…` gets 400 `provider.invalid-request` instead); xAI `provider.auth` 400 in 2 s; OpenCode `provider.auth` 401 in 1 s; OpenAI `provider.auth` 401 after 66 s; **GitLab retries 10 times over 94 s and ends as `provider.unknown` "GitLab API key is missing"**, so Flow has to read that message as a sign-in failure. Snowflake with a real account (O10): an access token that has expired while the stored `expires` says it has not gets 401 "OAuth access token expired", and opencode renews once and retries, so the run goes on; a revoked access token with a spent refresh token fails in 1 s as `unknown`, not `provider.auth`: "Snowflake token request failed (400): … invalid_grant" |
