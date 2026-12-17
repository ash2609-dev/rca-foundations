/**
 * csvTools.js
 *
 * Pure helpers for rlmProductCsvLoader: CSV parsing and the client-side check of a file against an upload
 * type. The server repeats the header check (RLM_ProductCsvLoaderController.validateHeader), so this file
 * exists to give the user an answer before anything is sent, not to be the only guard.
 */

export const MAX_BYTES = 2000000;
export const MAX_ROWS = 2000;

/** RFC 4180 subset: quoted fields, doubled quotes, line breaks inside quotes, CRLF or LF, optional BOM. */
export function parseCsv(text) {
    const rows = [];
    if (!text) {
        return rows;
    }
    const src = text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
    let row = [];
    let field = '';
    let inQuotes = false;
    let quoted = false;
    for (let i = 0; i < src.length; i++) {
        const c = src[i];
        if (inQuotes) {
            if (c === '"') {
                if (src[i + 1] === '"') {
                    field += '"';
                    i++;
                } else {
                    inQuotes = false;
                }
            } else {
                field += c;
            }
        } else if (c === '"' && field === '') {
            inQuotes = true;
            quoted = true;
        } else if (c === ',') {
            row.push(field);
            field = '';
            quoted = false;
        } else if (c === '\n' || c === '\r') {
            if (c === '\r' && src[i + 1] === '\n') {
                i++;
            }
            row.push(field);
            field = '';
            if (!(row.length === 1 && row[0] === '' && !quoted)) {
                rows.push(row);
            }
            row = [];
            quoted = false;
        } else {
            field += c;
        }
    }
    if (field !== '' || row.length > 0) {
        row.push(field);
        rows.push(row);
    }
    return rows;
}

/** Columns a user supplies: the plan header without SFDMU `$$` composite-key columns. */
export function userColumns(type) {
    return type.headers.filter((h) => !h.startsWith('$$'));
}

/** A header-only CSV for a type, so business users start from the right columns. */
export function buildTemplate(type) {
    return userColumns(type).join(',') + '\n';
}

function keyColumnPresent(header, keyPart) {
    // CurrencyIsoCode is only a key part in a multi-currency org; the server skips it when the org has no such field.
    if (keyPart === 'CurrencyIsoCode') {
        return true;
    }
    const rel = keyPart.includes('.') ? keyPart.split('.')[0] + '.' : null;
    return header.some((h) => h === keyPart || (rel !== null && h.startsWith(rel)));
}

/** Header problems for one type: empty, duplicate, unknown or mis-cased columns, and missing key columns. */
export function headerProblems(type, header) {
    const problems = [];
    const byLower = new Map(type.headers.map((h) => [h.toLowerCase(), h]));
    const seen = new Set();
    header.forEach((h) => {
        if (!h) {
            problems.push('The header row has an empty column name.');
            return;
        }
        if (seen.has(h.toLowerCase())) {
            problems.push('Column "' + h + '" appears more than once.');
        }
        seen.add(h.toLowerCase());
        const canonical = byLower.get(h.toLowerCase());
        if (!canonical) {
            problems.push('Unexpected column "' + h + '".');
        } else if (canonical !== h) {
            problems.push('Column "' + h + '" must be written exactly as "' + canonical + '".');
        }
    });
    type.keyColumns.forEach((k) => {
        if (!keyColumnPresent(header, k)) {
            problems.push('Required key column "' + k + '" is missing.');
        }
    });
    return problems;
}

/** Hand a text file to the browser as a download. */
export function downloadCsv(fileName, text) {
    const link = document.createElement('a');
    link.href = 'data:text/csv;charset=utf-8,' + encodeURIComponent(text);
    link.download = fileName;
    link.click();
}

/** Other types the file would pass as, so a wrong choice can be named and corrected. */
export function suggestTypes(types, selectedKey, header) {
    return types.filter((t) => t.key !== selectedKey && headerProblems(t, header).length === 0 && header.length > 0);
}

function check(id, label, passed, detail) {
    return { id, label, passed, detail: detail || '' };
}

function summarize(list, max = 4) {
    const shown = list.slice(0, max).join(' ');
    return list.length > max ? shown + ' (and ' + (list.length - max) + ' more)' : shown;
}

/**
 * Validate a file against the chosen upload type.
 * @param {{name:string,size:number,text:string}} file
 * @param {object} type one entry from getUploadTypes
 * @param {object[]} allTypes every upload type, used to suggest the right one
 * @returns {{checks:object[], passed:boolean, header:string[], rows:string[][], suggestion:string}}
 */
export function validateFile(file, type, allTypes) {
    const checks = [];
    const nameOk = /\.csv$/i.test(file.name || '');
    checks.push(check('ext', 'File is a .csv', nameOk, nameOk ? '' : 'Save the file as CSV (comma separated) and upload again.'));

    const sizeOk = file.size > 0 && file.size <= MAX_BYTES;
    checks.push(
        check(
            'size',
            'File size is within 2 MB',
            sizeOk,
            sizeOk ? '' : file.size > 0 ? 'Split the file into parts under 2 MB.' : 'The file is empty.'
        )
    );

    const table = parseCsv(file.text || '');
    const header = table.length ? table[0].map((h) => h.trim()) : [];
    const rows = table.slice(1);

    const hasRows = header.length > 0 && rows.length > 0;
    checks.push(
        check(
            'rows',
            'File has a header and at least one data row',
            hasRows,
            hasRows ? rows.length + ' data row(s)' : 'Add data rows under the header.'
        )
    );
    const countOk = rows.length <= MAX_ROWS;
    checks.push(
        check(
            'count',
            'File has at most ' + MAX_ROWS + ' rows',
            countOk,
            countOk ? '' : 'This file has ' + rows.length + ' rows. Split it.'
        )
    );

    let suggestion = '';
    if (header.length > 0) {
        const problems = headerProblems(type, header);
        checks.push(
            check('columns', 'Columns match "' + type.label + '"', problems.length === 0, problems.length === 0 ? '' : summarize(problems))
        );
        if (problems.length > 0) {
            const alt = suggestTypes(allTypes || [], type.key, header);
            if (alt.length > 0) {
                suggestion = 'This file matches "' + alt[0].label + '". Choose that type instead.';
            } else if (file.name) {
                const byName = (allTypes || []).find((t) => t.fileName.toLowerCase() === file.name.toLowerCase());
                if (byName && byName.key !== type.key) {
                    suggestion = 'The file name suggests "' + byName.label + '".';
                }
            }
        }
        const width = header.length;
        const ragged = rows.map((r, i) => (r.length === width ? 0 : i + 2)).filter((n) => n > 0);
        checks.push(
            check(
                'shape',
                'Every row has ' + width + ' columns',
                ragged.length === 0,
                ragged.length === 0 ? '' : 'Check row ' + ragged.slice(0, 5).join(', ') + (ragged.length > 5 ? ' and more.' : '.')
            )
        );
    }

    return {
        checks,
        passed: checks.every((c) => c.passed),
        header,
        rows,
        suggestion
    };
}
