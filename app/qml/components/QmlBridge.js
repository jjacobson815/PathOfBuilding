.pragma library

function toArray(v) {
    if (Array.isArray(v)) return v;
    if (v && typeof v !== "string" && typeof v.length === "number") {
        var out = [];
        for (var i = 0; i < v.length; i++) out.push(v[i]);
        return out;
    }
    return [];
}

// A local file path from the bridge as an image URL; "" stays "".
function fileUrl(path) {
    if (!path) return "";
    var p = String(path).replace(/\\/g, "/");
    return (p.charAt(0) === "/" ? "file://" : "file:///") + p;
}
