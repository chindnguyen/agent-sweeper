---
title: Disk alerts and growth
description: How Agent Sweeper warns you about low disk space and about items that grow fast.
---

# Disk alerts and growth

Both only read. Neither cleans anything.

## Disk alerts

On by default. Agent Sweeper checks the startup disk and the disks holding your project folders every 15 minutes and when the Mac wakes.

- Below **30 GB** free, the menu bar icon turns orange; below **10 GB**, red.
- A notification is posted when a threshold is crossed, not again until free space recovers.
- Free space is the real free space, as Disk Utility and `df` show it. What macOS could free by itself is shown separately.

## Growth watching

Agent Sweeper keeps the size of every item for 30 days and notices when:

- an item grows **5 GB** or more in a day, or a whole category twice that;
- a new item appears that is already 5 GB or more;
- an item grows much faster than usual for it;
- a new file of **2 GB** or more appears inside a scanned item;
- a disk loses 10 GB of free space within an hour or a day.

The Overview shows a **Fast growth** card and a chart of free space over time. Click an item in the card, the growth line in the menu bar or a notification's **View** to open its category page with the item shown, opened and highlighted (during a scan, as soon as the scan lists it). An item that was cleaned or removed since stays on the card with an **In Trash**, **Cleaned** or **Gone** badge and can't be opened; each item's details show its size over 30 days, its largest subfolders and big files. Notifications have **View** and **Ignore this item** buttons, and are limited to a few a day. A weekly summary on Sunday is available in Settings, off by default.

This data stays on your Mac, and file contents are never read.
