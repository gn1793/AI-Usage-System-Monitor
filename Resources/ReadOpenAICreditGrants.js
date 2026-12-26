// Read the user's existing Brave tab. Never read cookies, tokens or other tabs' content.
function run(argv) {
    const browser = Application('com.brave.Browser');
    const target = 'https://platform.openai.com/settings/organization/billing/credit-grants';
    if (!browser.running()) return JSON.stringify({error: 'browser_not_running'});
    const extract = argv[0];
    if (!extract) return JSON.stringify({error: 'browser_error'});
    try {
        const matches = [];
        for (const window of browser.windows()) {
            for (const tab of window.tabs()) {
                const url = tab.url();
                if (url && url.split(/[?#]/)[0].replace(/\/$/, '') === target) matches.push(tab);
            }
        }
        if (!matches.length) return JSON.stringify({error: 'tab_missing'});
        const active = browser.windows[0].activeTab();
        const selected = matches.find(tab => tab.id() === active.id());
        if (matches.length > 1 && !selected) return JSON.stringify({error: 'multiple_tabs'});
        const tab = selected || matches[0];
        // A reload can briefly report "not loading" while the old document is still active.
        const oldDocument = tab.execute({javascript: 'String(performance.timeOrigin)'});
        tab.reload();
        const deadline = Date.now() + 20000;
        let sample;
        let sampleSince;
        while (Date.now() < deadline) {
            delay(0.3);
            const url = tab.url();
            if (!url || url.split(/[?#]/)[0].replace(/\/$/, '') !== target) return JSON.stringify({error: 'login_required'});
            if (tab.loading()) continue;
            const result = tab.execute({javascript: 'JSON.stringify({document: String(performance.timeOrigin), grants: ' + extract + '})'});
            if (!result) continue;
            const current = JSON.parse(result);
            if (current.document === oldDocument || current.grants.error === 'table_not_ready') {
                sample = undefined;
                continue;
            }
            const value = JSON.stringify(current.grants);
            if (sample !== value) {
                sample = value;
                sampleSince = Date.now();
            } else if (Date.now() - sampleSince >= 600) {
                return value;
            }
        }
        return JSON.stringify({error: 'table_not_ready'});
    } catch (error) {
        const message = String(error);
        if (error.errorNumber === -1743 || /not authorized|not permitted|권한|승인/.test(message)) return JSON.stringify({error: 'automation_denied'});
        if (/javascript|자바스크립트/i.test(message)) return JSON.stringify({error: 'javascript_disabled'});
        return JSON.stringify({error: 'browser_error'});
    }
}
