"""Exercise dist in Chromium. All network routes intercepted, synthetic SQL only."""
import os
from pathlib import Path
from urllib.parse import urlparse, parse_qs

from playwright.sync_api import sync_playwright, expect

DIST = Path(__file__).resolve().parents[1] / "dist"


def browser_checks(rpc, coverage):
    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(executable_path=os.getenv('CHROMIUM') or None)
        for width, theme in ((1220, "light"), (360, "dark")):
            page = browser.new_page(viewport={"width": width, "height": 900}, color_scheme=theme)
            page.set_default_timeout(4500)
            errors, calls, delayed = [], [], []
            page.on("pageerror", lambda error: errors.append(str(error)))

            def network(route):
                req = route.request
                url = urlparse(req.url)
                path = url.path
                if url.hostname != "example.invalid":
                    errors.append("Unexpected destination")
                    return route.abort()
                if path == "/api/app-config":
                    return route.fulfill(json=dict(supabaseUrl="https://example.invalid",
                                                   publishableKey="sb_publishable_synthetic"))
                if path == "/auth/v1/token":
                    return route.fulfill(json=dict(access_token="synthetic", refresh_token="synthetic",
                                                   user=dict(id="fictional", email="test@example.invalid")))
                if path.startswith('/auth/'):
                    return route.fulfill(json={})
                if path == "/api/knowledge":
                    action = parse_qs(url.query)["action"][0]
                    if action == 'summary':
                        return route.fulfill(json=dict(messagesEnabled=True, records=12, sources=1,
                                                       passages=11, decisions=0))
                    return route.fulfill(json={"rows": coverage if action == "message-coverage" else []})
                if path == "/api/messages":
                    assert not url.query and req.method == "POST" and req.headers["authorization"] == "Bearer synthetic"
                    payload = req.post_data_json
                    calls.append(payload["action"])
                    if payload.get("query") == "delayed":
                        delayed.append(route)
                        return
                    return route.fulfill(json=rpc(payload))
                if path.startswith('/api/'):
                    errors.append(path)
                    return route.abort()
                asset = DIST / (path[1:] or 'index.html')
                assert asset.parent == DIST and asset.is_file()
                return route.fulfill(path=asset)

            page.route("**/*", network)
            page.goto('https://example.invalid/')
            page.locator('#email').fill('test@example.invalid')
            page.locator('#password').fill('synthetic')
            page.locator('#login-button').click()
            page.locator('#msg-tab').click()
            expect(page.locator('#msg-coverage')).to_contain_text('12 messages')
            search = page.locator('#msg-form input[name=query]')
            search.fill('garden gate')
            page.locator('#msg-form select[name=mode]').select_option('phrase')
            search.press('Enter')
            hits = page.locator('.msg-hit')
            expect(hits).to_have_count(3)
            expect(page.locator('body')).to_be_visible()
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
            if os.getenv("MY_MESSAGES_PROOF"):
                page.screenshot(path=os.getenv("MY_MESSAGES_PROOF") + str(width) + ".png", full_page=True)
            hits.nth(1).press('Enter')
            expect(page.locator('#msg-selected')).to_contain_text('The garden gate?')
            assert page.locator('#msg-thread .msg-bubble').count() == 6
            page.locator('#msg-selected button').click()
            expect(page.locator('#msg-detail')).to_contain_text('entry 3')
            page.keyboard.press('Escape')
            page.locator('#msg-back').click()
            expect(hits.nth(1)).to_be_focused()
            expect(search).to_have_value('garden gate')
            search.fill('🧭')
            page.locator('#msg-submit').click()
            expect(hits).to_have_count(1)
            expect(hits.first).to_contain_text('<b>Sample</b>')
            assert not hits.first.locator('b').count()
            page.locator('#msg-clear').click()
            page.locator('#msg-extra summary').click()
            page.locator('#msg-form select[name=attachment]').select_option('yes')
            page.locator('#msg-submit').click()
            expect(hits).to_have_count(3)
            expect(hits.nth(1)).to_contain_text('No plain-text body')
            page.locator('#msg-clear').click()
            search.fill('delayed')
            page.locator('#msg-submit').click()
            expect(page.locator('#msg-status')).to_contain_text('Searching')
            page.locator('#settings-open').click()
            page.locator('#sign-out').click()
            expect(page.locator('#workspace')).to_be_hidden()
            assert delayed
            delayed.pop().fulfill(json=rpc(dict(action="search",query="garden")))
            page.wait_for_timeout(80)
            expect(search).to_have_value('')
            assert not hits.count() and not page.locator('#msg-detail').inner_text()
            assert 'garden' not in page.url and set(calls) == {'search', 'read', 'context'}
            assert not errors, errors
            page.close()
        browser.close()
    print('Desktop and mobile Chromium checks passed.')
