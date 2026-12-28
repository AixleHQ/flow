# Connecting an agent

Flow runs your work on an agent you already have an account for: Claude Code,
Codex, Gemini and so on. You connect it once, and every run you start signs in as
you.

Connect an agent during onboarding, or later in **Profile → Account → Agent
Runtimes**. Press **Connect** and a terminal opens in the page with the agent's own
sign-in in it. When you finish, Flow saves the login and the terminal closes by
itself.

One agent is enough to start. If you have several accounts, connect the one your
company pays for.

## Using the terminal

You don't need to know any commands. Four things are enough:

- **Click inside the terminal** first, so it receives what you type.
- **Choose from a list** with the ↑ and ↓ keys, then press **Enter**. The mouse
  does not select items.
- **Open a link** by clicking it. It opens in a new tab; leave the Flow tab open.
- **Paste** with **Cmd+V** on a Mac or **Ctrl+V** on Windows and Linux, then press
  **Enter**.

If something goes wrong, press **Start over** under the terminal. It opens a fresh
sign-in, and any old link or code stops being useful.

## Claude Code

**You need** a Claude subscription (Pro, Max, Ultra, Team or Enterprise), an
Anthropic Console account, or Amazon Bedrock.

1. Choose how you use Claude and press **Enter**. With a subscription, keep the
   first option, **Claude account with subscription**.
2. Click the link that starts with `https://claude.ai` and sign in.
3. Copy the code the page shows, paste it where the terminal says **Paste code here
   if prompted**, and press **Enter**.

If Claude says the code is not valid, it was probably cut off or has expired. Press
**Start over** and copy the whole code.

**Amazon Bedrock:** connect it from your **Profile**, not during onboarding. Choose
**3rd-party platform**, **Amazon Bedrock**, **AWS profile**, then **aixle-bedrock**.
Flow then asks for your AWS account.

Anthropic's guide: [Log in to Claude Code](https://code.claude.com/docs/en/authentication#log-in-to-claude-code).

## Cursor CLI

**You need** a Cursor account.

1. Click the link that starts with `https://cursor.com` and sign in.
2. Approve the login on that page. There is no code to copy.

To sign in from your phone instead, press **q** in the terminal and scan the QR code.

## OpenAI Codex

**You need** a ChatGPT account with access to Codex.

**Before you start**, turn on device code login in ChatGPT. It is in your security
settings for a personal account. In a company workspace, an admin turns it on in the
workspace permissions. Without it, this sign-in does not work.

1. Click the link in the terminal and sign in to ChatGPT.
2. Type the one-time code from the terminal into the page. It works for 15 minutes.

OpenAI's guide: [Device code authentication](https://learn.chatgpt.com/docs/auth#preferred-device-code-authentication-beta).

## Gemini CLI

**You need** a Gemini API key. Signing in with a Google account does not work here.

1. Open [Google AI Studio](https://aistudio.google.com/api-keys), press **Create API
   key** and copy the key.
2. Paste it into the terminal and press **Enter**.

Google bills usage to the project the key belongs to. Google's guide:
[Using Gemini API keys](https://aistudio.google.com/docs/api-key).

## Antigravity CLI

**You need** a Google account with access to Antigravity.

1. Keep **Continue with Google** selected and press **Enter**.
2. Click the link and sign in with Google.
3. Copy the code the page shows, paste it into the terminal and press **Enter**.
4. Under **Select plan**, keep your plan selected and press **Enter**. If your company
   gave you a Google Cloud project for this, choose **Other plan options** and enter it.

Google's guide: [Remote sign-in](https://antigravity.google/docs/install/?tab=cli#remote-ssh-oauth-flow).
It describes a remote server, and the steps are the same here.

## Grok

**You need** an xAI account with access to Grok Build.

1. Click the link in the terminal and sign in.
2. Check that the page shows the same code as the terminal, and confirm.

xAI's guide: [Device code](https://docs.grok.com/build/enterprise#device-code).

## Kiro CLI

**You need** a Kiro account.

1. Choose how you sign in to Kiro and press **Enter**: Builder ID, Google, GitHub or
   your organization.
2. For **Your Organization**, enter your work email or the start URL your admin gave
   you.
3. Click the link, check that the code matches the one in the terminal, and approve.

An organization can turn this kind of sign-in off. If yours has, ask its Kiro admin.

Kiro's guide: [Device flow](https://kiro.dev/docs/getting-started/authentication/#device-flow).

## GitHub Copilot CLI

**You need** a GitHub account with a Copilot plan. If your organization pays for it,
an admin has to enable the **Copilot CLI** policy.

1. Click the link in the terminal and sign in to GitHub.
2. Type the code from the terminal into the page and approve.

GitHub's guide: [Authenticate with copilot login](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/authenticate-copilot-cli#authenticate-with-copilot-login).

## OpenCode

**You need** an account or an API key with one model provider, such as OpenAI,
GitHub Copilot or OpenCode's own.

1. Choose the provider with the ↑ and ↓ keys, or type its name to search, and press
   **Enter**.
2. If you are asked for a login method, choose one the same way.
3. Paste your API key and press **Enter**, or click the link and sign in.

Connect one provider only. Some sign-ins do not work in Flow, and the terminal says
so when you pick one; [Runtimes](/docs/runtimes#credentials) lists them.

OpenCode's guide: [Providers](https://opencode.ai/docs/providers/).

## If you are stuck

- **The link does not open.** Your browser may have blocked the new tab. Allow
  pop-ups for Flow, or copy the address and open it yourself.
- **You signed in, but the terminal is still waiting.** Check for a code on the
  provider's page that you still have to paste or confirm.
- **The sign-in ran out of time.** Codes and links are short-lived. Press **Start
  over**.
- **You were signed in to the wrong account.** Sign out on the provider's site, or
  open the link in a private window, then press **Start over**.

You can also choose **Skip for now** during onboarding and connect an agent later.
Until you do, you can look around, but nothing runs on your behalf.
