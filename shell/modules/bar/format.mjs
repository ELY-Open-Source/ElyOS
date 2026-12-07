// Fills the {name} variables of a zh_CN text; a variable without a value is an error, not an empty string.
export function fill(template, values) {
    return template.replace(/\{([a-z_]+)\}/g, (_match, name) => {
        if (!(name in values))
            throw new Error(`no value for {${name}} in "${template}"`);
        return String(values[name]);
    });
}
