"""Screenshot the dashboard at the current demo stage."""
import sys

from playwright.sync_api import sync_playwright

stage = sys.argv[1]
out = f"docs/dashboard-stage{stage}.png"
with sync_playwright() as p:
    browser = p.chromium.launch(
        executable_path="/home/hatch/.cache/ms-playwright/chromium_headless_shell-1148/chrome-linux/headless_shell"
    )
    page = browser.new_page(viewport={"width": 1280, "height": 900})
    page.goto("http://127.0.0.1:8899/index.html")
    page.wait_for_timeout(2500)
    page.screenshot(path=out, full_page=True)
    browser.close()
print("wrote", out)
