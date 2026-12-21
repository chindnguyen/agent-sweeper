---
title: Sharing a cleanup
description: The card Agent Sweeper shows after a big clean, what it shares and how to turn it off.
---

# Sharing a cleanup

While a clean you started runs, the top of the page shows its progress: how many items are done, the size cleaned so far and the item being cleaned. Each item is checked again right before it is cleaned, and anything just used is skipped.

When the clean you started reclaims **5 GB** or more, the top of the Overview shows a **Reclaimed** card instead of the usual result line. It lists how many items were cleaned, skipped or failed, free space before and after, the size per category, and the total Agent Sweeper has reclaimed since you started using it.

Automatic cleaning, shutting down or erasing simulators and cleans under 5 GB never show it.

## The buttons

- **Copy** copies a short text with the numbers, at most the 3 largest categories and a link to the website.
- **Save Image…** saves a 1200 × 630 PNG, always dark, sized for link previews on X, LinkedIn and Slack.
- **Share…** opens the macOS share menu (Messages, Mail, AirDrop and the services you have) with the image and the text.

Nothing is sent unless you click one of these and choose where it goes. The app has no social accounts and never posts for you.

## What is in the image and the text

Only sizes and category names, in the app's language, for example: "I just reclaimed 63 GB my AI coding agents left behind: 41 GB of old git worktrees, 12 GB of iOS simulators, 8 GB of caches." Never a path, a repo or simulator name, your Mac's name or an account. The link is the website's home page, with no identifier.

Sizes from 10 GB are rounded to whole gigabytes; smaller ones keep one decimal.

## How long it stays

It closes on its own 2 minutes after you see it, unless the mouse is over it. It also goes when you close it, the next scan finishes or you quit the app. While it is there, the menu bar menu has a **Reclaimed … · share** line that opens it.

## Turning it off

Click **Don't suggest sharing again** on the card, or turn off **Suggest sharing after a clean** in Settings › General. Turn the switch back on to see the card again.
