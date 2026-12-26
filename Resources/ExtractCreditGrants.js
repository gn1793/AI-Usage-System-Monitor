(function () {
    const targetPath = '/settings/organization/billing/credit-grants';
    if (location.origin !== 'https://platform.openai.com' || location.pathname.replace(/\/$/, '') !== targetPath) {
        return {error: 'login_required'};
    }
    const waiting = {error: 'table_not_ready'};
    if (document.readyState !== 'complete') return waiting;

    const value = cell => cell.innerText.replace(/\s+/g, ' ').trim();
    const required = ['received', 'state', 'balance', 'expires'];
    for (const table of document.querySelectorAll('table')) {
        const headers = Array.from(table.querySelectorAll('thead th'), cell => value(cell).toLowerCase());
        const indices = required.map(name => headers.indexOf(name));
        if (indices.includes(-1)) continue;
        if (table.closest('[aria-busy="true"]') || table.querySelector('[aria-busy="true"], [role="progressbar"]')) return waiting;

        const bodyRows = Array.from(table.querySelectorAll('tbody tr'));
        if (!bodyRows.length) return waiting;
        const rows = [];
        for (const tr of bodyRows) {
            const cells = Array.from(tr.querySelectorAll('td'), value);
            if (cells.length === 1 && bodyRows.length === 1 &&
                /^(?:no (?:credit )?grants(?: (?:found|available|yet))?|no data(?: available)?|no results(?: found)?)\.?$/i.test(cells[0])) {
                // A rendered empty-state message confirms that the completed table has no grants.
                break;
            }
            if (cells.length !== headers.length) return waiting;
            const row = indices.map(index => cells[index]);
            if (!row[1] || (row[1].toLowerCase() === 'available' && row.some(cell => !cell))) return waiting;
            rows.push(row);
        }
        if (!/\bUSD\b/.test(document.body.innerText)) return {error: 'unsupported_currency'};
        return {currency: 'USD', rows};
    }
    return waiting;
})()
