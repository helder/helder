function check(): void {
    const d = new globalThis.TextDecoder();
    const part1 = d.decode(new Uint8Array([0xf0, 0x9f]), {stream: true});
    const part2 = d.decode(new Uint8Array([0x98, 0x80]), {stream: true});
    const end = d.decode();
    if (part1 + part2 + end !== "😀") throw new Error("unexpected UTF-8 stream result: " + (part1 + part2 + end));

    const sjis = new globalThis.TextDecoder("shift_jis");
    const s1 = sjis.decode(new Uint8Array([0x82]), {stream: true});
    const s2 = sjis.decode(new Uint8Array([0xa0]));
    if (s1 + s2 !== "あ") throw new Error("unexpected Shift_JIS stream result: " + (s1 + s2));
}
check();
