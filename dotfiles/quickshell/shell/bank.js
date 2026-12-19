function numericRange(lo, hi) {
    const out = [];
    for (let i = lo; i <= hi; i++)
        out.push(i);
    return out;
}

function bankWorkspaces(opts) {
    if (opts.backpack && opts.glasses)
        return numericRange(1, 20);
    if (opts.dual)
        return opts.top ? numericRange(11, 20)
            : opts.internalBottom ? numericRange(1, 10)
            : opts.ownWorkspaces;
    if (opts.glasses)
        return numericRange(1, 10);
    if (opts.external)
        return opts.ownWorkspaces;
    if (opts.top)
        return opts.glassesPresent ? numericRange(11, 20) : numericRange(1, 20);
    return numericRange(1, 10);
}

function workspaceFocusDispatch(id) {
    return "hl.dsp.focus({workspace = '" + id + "'})";
}

if (typeof module !== "undefined" && module.exports) {
    module.exports = { bankWorkspaces, workspaceFocusDispatch };
}
