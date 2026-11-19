## Install

1. Download `NTFS-for-Mac-*.dmg` below, open it and drag **NTFS for Mac** to **Applications**.
2. Open the app. macOS says it can't check it for malicious software, because this build isn't notarised by
   Apple yet. Click **Done**.
3. Open **System Settings → Privacy & Security**, scroll down to the message about NTFS for Mac, click
   **Open Anyway** and confirm with your password. You only do this once.

If you prefer Terminal, this does the same as step 3:

```bash
xattr -dr com.apple.quarantine "/Applications/NTFS for Mac.app"
```

To check the download, compare its checksum with the `.sha256` file:

```bash
shasum -a 256 ~/Downloads/NTFS-for-Mac-*.dmg
```

Requires macOS 26 Tahoe. Runs on Intel and Apple silicon.
