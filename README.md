# claude-session-sync

Bring your old **Claude Code** sessions back after you switch Claude accounts in the **Claude desktop app for Windows**. One double-click.

> Unofficial community tool. It is not made or supported by Anthropic. It relies on the app's internal, undocumented file layout, which can change in any update. Read "Limits" first.

## The problem

You switch to another Claude account on the same PC and the Code tab sidebar looks empty. Nothing was deleted:

| What | Where | Scope |
|---|---|---|
| Chat transcripts and project memory | `%USERPROFILE%\.claude\projects\` | shared by every account on this Windows user |
| The session **list** shown in the sidebar | `...\Claude\claude-code-sessions\<accountId>\<orgId>\local_*.json` | **one list per account** |

This tool copies the `local_*.json` index files from your other accounts into the account you are signed in with. It never touches the chat transcripts, and everything it does to the list can be undone.

## Use

1. Sign in to the account you want to use and open the **Code** tab once (this creates its session folder).
2. Download this repo and double-click **`Sync-Claude-Sessions.bat`** from File Explorer. Do not run it from a terminal inside the Claude app: it refuses, because it must close the app.
3. Read the `Target:` line. It must be the account you just signed in with. Type `Y` and press Enter.
4. The tool closes the Claude desktop app, backs up, copies the sessions, and reopens the app.

Switch accounts again later? Repeat the same steps. If nothing is new the app is not closed. For each session in another account:

| In the account you sync to | Result |
|---|---|
| Not there | copied (`COPY`) |
| There, same chat, but older than the other account's entry | refreshed (`UPDATE`); it stays archived or unarchived as you left it |
| There, but you continued it separately in both accounts | your version stays, and the other one is added as `[<account>] <title>` (`COPY (other version)`) |
| You deleted it there | stays deleted (`SKIP (deleted in target)`) |

Archived sessions stay archived when copied, so look under the sidebar's archived filter before concluding that one is missing.

**Two or more accounts, no switching:** double-click `Sync-All-Accounts.bat` instead. In one run, every account that has sessions receives the new and newer ones from the others, whichever account is signed in. Use it after you create sessions on either account.

**Undo:** double-click `Undo-Sync-Claude-Sessions.bat`. It removes the files the last run added and restores the entries it refreshed.

Preview without changing anything (the app can stay open):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\sync-claude-sessions.ps1
```

Other options (`-AllAccounts`, `-TargetAccount`, `-SourceAccount`, `-DataRoot`, `-BackupDir`, `-BackupOnly`, `-Apply`) are described at the top of the script.

## How it picks the account

It reads `lastKnownAccountUuid` from the app's `config.json` (just that one value, never the token caches next to it) and uses that account as the target.

The app's data folder has moved between versions, so the script looks in all known places and uses the one the app wrote to most recently (it prints it as `Claude data:`):

| App version | Data folder |
|---|---|
| Store build 5.x | `%LOCALAPPDATA%\Claude-Data\claude_<id>` |
| Store build 2.x | `%LOCALAPPDATA%\Packages\Claude_<id>\LocalCache\Roaming\Claude` |
| Other installs | `%APPDATA%\Claude` |

If yours is somewhere else, pass it yourself: `-DataRoot "<folder that contains claude-code-sessions>"`.

## Limits (please read)

- **Tested only** on Windows 10 with the Microsoft Store build of the Claude desktop app (2.26454.0.0 and 5.1231.2.0), in Windows PowerShell 5.1 and PowerShell 7. An app update can move the data folder again; if the script says it cannot find it, open an issue. Other Windows or app versions, and installs that are not the Store build, are untested. The step that closes and reopens the app recognises the Store build and its bundled Claude Code binary; it may not recognise other layouts, so close the app yourself first if it prints a warning.
- Only works for accounts used on the **same Windows user** on the same PC. It does not sync across machines.
- A copied session reopens, but Claude shows a notice that earlier "thinking" belongs to another organization and cannot be reused. Claude then re-reads the session, so the first replies can be slower and cost more tokens. For very long sessions it can be cheaper to start a new session in the same project folder.
- After copying, the two accounts no longer sync titles or "last activity". Run the tool again to pull in later changes.
- Windows only. The script is PowerShell.

## Safety and privacy

- The tool makes no network calls and sends nothing anywhere.
- A one-click run writes a backup of `%USERPROFILE%\.claude\projects` (all your chats and memory) and of the session list to a `backup\` folder **next to the script**. That folder holds sensitive data. It is git-ignored here. If you put this tool in a synced folder (OneDrive, Dropbox), exclude `backup\` and delete it when you no longer need it.
- Copy logs, and the previous version of each refreshed entry, go to `logs\`, also git-ignored. `Undo` reads them.

## Tiếng Việt (tóm tắt)

Khi đổi tài khoản Claude trên cùng một máy Windows, tab Code bị trống vì danh sách phiên được lưu **riêng theo tài khoản**, còn nội dung chat và memory (`%USERPROFILE%\.claude\projects`) thì dùng chung. Tool này chép file danh sách phiên từ các tài khoản khác sang tài khoản bạn đang đăng nhập.

1. Đăng nhập tài khoản muốn dùng, mở tab Code một lần.
2. Double-click `Sync-Claude-Sessions.bat` từ File Explorer (không chạy từ terminal trong app).
3. Đọc dòng `Target:` xem có đúng tài khoản không, gõ `Y`.
4. Muốn hoàn tác: double-click `Undo-Sync-Claude-Sessions.bat`.

Phiên có ở cả hai tài khoản được cập nhật theo bản mới hơn. Nếu bạn đã chat tiếp riêng ở cả hai bên, bản bên kia được thêm thành mục `[<mã tài khoản>] <tên>`. Phiên bạn đã xóa thì không bị chép lại.

Lưu ý: chỉ kiểm thử với bản Store của app trên Windows 10. Thư mục `backup\` chứa toàn bộ chat của bạn, đừng đưa lên GitHub hay thư mục đồng bộ đám mây.

## License

MIT, see `LICENSE`.
