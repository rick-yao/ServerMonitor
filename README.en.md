# ServerMonitor

[简体中文](README.md) | English

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![macOS](https://img.shields.io/badge/macOS-15%2B-black.svg)](https://github.com/rick-yao/ServerMonitor/releases/latest)
[![Release](https://img.shields.io/github/v/release/rick-yao/ServerMonitor)](https://github.com/rick-yao/ServerMonitor/releases/latest)

A clean, lightweight **macOS app for monitoring your Mac and remote Linux servers**.  
Nothing to install on your servers—just connect and keep an eye on everything right from your Mac menu bar or dashboard.

---

## ✨ Highlights

- **Zero Setup on Your Servers**  
  No agents, background services, or plugins to install on your Linux servers. If you can connect via SSH, you're ready to go.
- **One-Click Local Mac Monitoring**  
  Toggle **"Monitor Local Mac" (检测本机)** in Settings to monitor your own Mac directly without SSH—pinned neatly at the top of your list.
- **All Key Stats at a Glance**  
  Track live **CPU (including per-core load)**, **Memory & Swap**, **GPU (integrated & discrete)**, **Network speed & traffic**, **Disk space & I/O**, **Top processes**, and **Docker / Podman containers**.
- **Lives in Your Menu Bar, Barely Uses Memory**  
  Pin your most important server (or your local Mac) to the macOS menu bar for an instant status dot (green = online, gray = offline) and a one-click popover card. When you close the main window, it quietly stays in the background using only **~13 MB of RAM**.
- **Thoughtful Everyday Touches**  
  One-click SSH config import, drag-to-reorder server cards, click-to-copy host details (IP, hostname, etc.), silent Launch at Login, and automatic Light / Dark mode support.

---

## 📥 Download & Install

1. Go to the [**Releases page**](https://github.com/rick-yao/ServerMonitor/releases/latest) and download the latest `.dmg` file (e.g., `ServerMonitor-v1.3.1-macOS-arm64.dmg`).
2. Double-click the `.dmg` file and drag **ServerMonitor** into your **Applications** folder.
3. Open **ServerMonitor** from Applications or Spotlight.

> **Seeing a macOS security warning on first launch?**  
> Because this is a free, community open-source app without a paid Apple Developer notarization certificate, macOS may say the app cannot be verified or is "damaged" on first launch. You can allow it in one quick step:
> - **Option 1**: Open **System Settings → Privacy & Security**, scroll down to the `ServerMonitor` notice, and click **Open Anyway**.
> - **Option 2**: Open **Terminal** and run:
>   ```bash
>   xattr -cr /Applications/ServerMonitor.app
>   ```

---

## 🚀 Quick Start

### 1. Monitor Your Own Mac (No SSH Needed)
Open **Settings** (`⌘ ,`), go to the **General** tab, and turn on **Monitor Local Mac (检测本机)**. Your Mac will appear right at the top.

### 2. Add a Remote Linux Server
Use the buttons in the top-right toolbar:
- **Add Manually (`+`)**: Enter a display name, host/IP, username, and your password or SSH key.
- **One-Click Import (`↓`)**: Already have hosts in `~/.ssh/config`? Import them in a couple of clicks.

### 3. Pin to the Menu Bar
Click the **pin icon** on any server card (or local Mac) to keep it in your top menu bar:
- A subtle **green or gray dot** on the menu bar icon shows live connection status.
- Under **Settings → Menu Bar**, you can also display live **CPU %** or **Network speed** right next to the icon.

### 4. Want to Try It Without a Server?
Turn on **Demo Mode** under **Settings → General** to explore the full interface with simulated live metrics—it won't touch any of your saved servers.

---

## ❓ FAQ

**Q: What systems are supported?**  
A: Requires **macOS 15.0 or later** on Apple Silicon (M1 / M2 / M3 / M4). Remote monitoring works with standard Linux distributions such as Ubuntu, Debian, Proxmox VE, etc.

**Q: Do I need to install anything on my Linux servers?**  
A: No. ServerMonitor only reads system stats and never installs agents or modifies server files.

**Q: Are my passwords stored safely?**  
A: Yes. Passwords are stored encrypted in the built-in **macOS Keychain**, never in plain text on disk.

**Q: Does it drain battery or memory in the background?**  
A: No. Closing the main window frees UI memory immediately, leaving a tiny ~13 MB menu bar helper that automatically pauses when your Mac sleeps.

---

## 📄 License

This project is completely open source under the [**MIT License**](LICENSE). Feel free to use, modify, share, and build upon it for both personal and commercial purposes.
