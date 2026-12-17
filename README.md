# Glide 2.1 for macOS

Glide is a personal, cloud-only Mac assistant. It can use an eligible ChatGPT plan for AI requests. It does not start Ollama, load local model weights or automatically switch to another provider if a request fails.

## Connect your ChatGPT plan

1. Open **Glide** from Spotlight or your personal Applications folder. Choose **Connect account** or use the gear → **Model**.
2. Choose **ChatGPT plan** and click **Continue with ChatGPT**. Use the browser to sign in, select the correct workspace and authorize plan usage for Glide. Sign in only on OpenAI’s site. You never need to enter a ChatGPT password or session token into Glide.
3. Return to Glide. Pick an available model. Glide initially prefers GPT-6.1 Terra for screen tasks if it is offered. Otherwise it looks for a Sol or mini model, then uses the first listed model. Explicit selections are remembered when still available.
4. **Test model** sends a short sample prompt without screen data. This consumes some of the selected allowance and reports the round-trip time. Click **Save** to use the account. Test the assistant in **Ask** mode before enabling desktop access.

[Sign in with ChatGPT](https://developers.openai.com/siwc/quickstart) supports plan usage for eligible ChatGPT Plus and Pro accounts. The permissions you grant determine whether Glide can perform inference. An account login alone does not authorize it. Each task can require multiple requests. Plan usage or available credits may apply. Review app limits through [Manage usage](https://chatgpt.com/settings/usage).

Glide retrieves the list of models for your account. Use **Refresh** if it changes. Reconnect an expired account, use **Add account** for a different workspace, or choose **Sign out** to clear its tokens on this Mac and request revocation. Account registration and the Mac’s identifier remain available for later sign-ins. If revocation is unavailable, disconnect Glide from ChatGPT settings.

## Other cloud options

These are separate choices in **Model → Provider**. They use provider API credentials and billing. Glide never switches to one automatically.

- **Gemini API** defaults to [Gemini 3.5 Flash-Lite](https://aistudio.google.com/docs/models/gemini-3.5-flash-lite) for low latency and image support. Open [Google AI Studio](https://aistudio.google.com/apikey) and create or choose an API key for an eligible Free Tier project. Enter it in Glide, test it, then save. Free-tier content may be used for product improvement. Avoid sending private screens. The [Google subscription pilot](https://aistudio.google.com/docs/google-ai-plan-in-other-apps) excludes AI Pro and Education accounts and only covers certain apps. Eligible Google AI Pro users may see [separate API credits](https://aistudio.google.com/docs/google-ai-plans) in AI Studio. Check the actual offer and billing setup before enabling any paid tier.
- **Claude API** uses an [Anthropic Console](https://platform.claude.com/) key. [Claude Free usage](https://support.claude.com/en/articles/13189465-log-in-to-your-claude-account) does not cover third-party API requests. [API billing](https://platform.claude.com/docs/en/about-claude/pricing) is separate.
- **OpenAI API** uses an API key and API balance. Pick **ChatGPT plan** for account sign-in.
- **OpenAI compatible** accepts a remote HTTPS Chat Completions base URL, model ID and optional key. Choose a trusted service with image support, or select **OCR text**.

## Desktop and voice

**Press Control + Option + Space once to start listening. Press it again to stop listening and cancel the current task.** The microphone starts off. Wait for “Listening…” and say a command, then pause. Glide stays ready for another phrase after it finishes. The same shortcut cancels a typed task or a pending review. You can change it under **Settings → Controls**. Close Settings before using it.

**Auto** is the initial mode. It runs actions immediately, including clicks and keystrokes that could send, overwrite or delete something. Stay nearby. Other voices can be picked up while the microphone is on. Use the mode menu beside the instruction field to change modes. Glide remembers your choice across launches.

| Mode | Behavior |
| --- | --- |
| Auto | Execute steps without Glide approval prompts. The default for new and upgraded users. |
| Review | Approve each desktop action. |
| Guide | Explain or highlight the screen without changing other apps. |
| Act | Perform actions automatically and pause for some sensitive steps. Watch closely. The checks can miss risky steps. |
| Ask | Text conversation with no desktop capture or computer control. |

Click the paper plane in the menu bar to show or hide the panel. Hiding stops voice and the current task. Right-click it for voice, settings, access and quit. Drag the title to move the panel. The eraser clears marks, the clock shows recent activity and the pencil clears session context.

Moving the pointer, scrolling or using the keyboard no longer pauses Glide. The first observation in a task selects the display under the pointer. Later observations stay on that display. You and Glide share a pointer. Switching apps before a pending click or keystroke can still stop that step to protect the destination.

**Emergency stop** with the red square, “Stop” while listening, or two presses of Escape within one second when Glide has focus or Accessibility access. Stopping cannot undo input already sent. The microphone button and **Command + D** with Glide focused toggle just voice input. A new spoken command can interrupt an active task.

Open **Settings → Access** for permissions. Screen Recording lets Glide observe the selected display. Accessibility enables clicks, typing and global double Escape. Voice requires Microphone and Speech Recognition. macOS controls these grants separately from Glide’s approval mode. After a locally signed update, if an enabled switch appears stale, remove just the affected Glide entry from the corresponding Privacy & Security pane and add the installed copy again where supported. Quit and reopen Glide, then check **Refresh access**.

Try **Open Calculator** to check app launching without sharing a screen. Other simple literal commands include **Press cmd+f**, **Type “Hello”** and **Clear annotations**. These use Mac functions directly. For a model-driven task, open an app and ask Guide to highlight a visible control.

## Privacy and limitations

Vision sends a frame of the display under the pointer to the selected cloud service for each observation. OCR text sends locally recognized text and positions instead. Both can reveal private information. Ask sends the conversation and custom instructions without a frame. Voice input uses Apple Speech, which may process audio remotely if on-device recognition is unavailable.

Glide stores provider keys and sign-in credentials in Keychain. It keeps recent activity in memory. Settings and custom instructions are saved locally. No audio or screen images are written to disk by Glide. Each provider has its own processing and retention policies. Never place secrets in custom instructions.

Glide reads updated frames and makes up to 16 steps per request. It waits for a complete model response before taking a step. Actual speed and accuracy depend on model, network, limits and target apps. The Mac handles input and annotations. Glide does not replicate OpenAI’s private real-time Skydive system.

## Build and verify

This source targets macOS 14 or newer using Apple frameworks and the Swift command-line tools. Run `./build.sh` for a sibling app or `./build.sh ../Glide.zip` for an archive. The installed Apple silicon build is locally ad hoc signed and has not been notarized for distribution.

Run `./test.sh` for offline checks. Add `--callback` for an end-to-end simulation with temporary signing keys, a loopback callback and mock endpoints. The tests use synthetic data, never a live account. Real account eligibility, screen access, latency and live voice input need to be checked on the Mac after authorization.
