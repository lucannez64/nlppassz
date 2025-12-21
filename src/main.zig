const std = @import("std");
const http = std.http;
const fs_lib = std.fs; // Renamed to avoid collision with "fs" (feminine singular) variable
const mem = std.mem;
const heap = std.heap;
const json = std.json;

// --- CONFIGURATION ---
const URL = "https://raw.githubusercontent.com/frodonh/french-words/main/french.txt";
const FILENAME = "french_full.txt";
const OUTPUT_FILE = "grammar_dict_fr.json";

// --- DATA STRUCTURES ---

const Subject = struct {
    word: []const u8,
    gender: []const u8,
};

const Object = struct {
    word: []const u8,
    gender: []const u8,
};

const AdjectiveForms = struct {
    ms: []const u8,
    fs: []const u8,
    mp: []const u8,
    fp: []const u8,
};

const FinalJson = struct {
    subjects: []Subject,
    verbs: [][]const u8,
    objects: []Object,
    adjectives: []AdjectiveForms,
};

// --- LOGIC REPLACEMENTS ---

fn guessGender(word: []const u8) []const u8 {
    if (mem.endsWith(u8, word, "age")) return "Masc";
    if (mem.endsWith(u8, word, "isme")) return "Masc";
    if (mem.endsWith(u8, word, "ement")) return "Masc";
    if (mem.endsWith(u8, word, "phone")) return "Masc";
    if (mem.endsWith(u8, word, "scope")) return "Masc";
    if (mem.endsWith(u8, word, "tion")) return "Fem";
    if (mem.endsWith(u8, word, "sion")) return "Fem";
    if (mem.endsWith(u8, word, "té")) return "Fem";
    if (mem.endsWith(u8, word, "ette")) return "Fem";
    if (mem.endsWith(u8, word, "ance")) return "Fem";
    if (mem.endsWith(u8, word, "ence")) return "Fem";
    if (mem.endsWith(u8, word, "ure")) return "Fem";
    if (mem.endsWith(u8, word, "e")) return "Fem";
    return "Masc";
}

fn conjugateThirdPerson(allocator: mem.Allocator, lemma: []const u8) !?[]const u8 {
    if (mem.endsWith(u8, lemma, "er")) {
        if (mem.eql(u8, lemma, "aller")) return try allocator.dupe(u8, "va");
        return try allocator.dupe(u8, lemma[0 .. lemma.len - 1]);
    }
    if (mem.endsWith(u8, lemma, "ir")) {
        const root = lemma[0 .. lemma.len - 1];
        return try std.fmt.allocPrint(allocator, "{s}t", .{root});
    }
    if (mem.endsWith(u8, lemma, "re")) {
        const root = lemma[0 .. lemma.len - 2];
        return try allocator.dupe(u8, root);
    }
    return null;
}

fn declineAdjective(allocator: mem.Allocator, lemma: []const u8) !AdjectiveForms {
    const masc_s = try allocator.dupe(u8, lemma);
    var fem_s: []const u8 = undefined;

    // --- Feminine Singular ---
    if (mem.endsWith(u8, masc_s, "e")) {
        fem_s = try allocator.dupe(u8, masc_s);
    } else if (mem.endsWith(u8, masc_s, "eux")) {
        const root = masc_s[0 .. masc_s.len - 1];
        fem_s = try std.fmt.allocPrint(allocator, "{s}se", .{root});
    } else if (mem.endsWith(u8, masc_s, "if")) {
        const root = masc_s[0 .. masc_s.len - 1];
        fem_s = try std.fmt.allocPrint(allocator, "{s}ve", .{root});
    } else if (mem.endsWith(u8, masc_s, "el") or mem.endsWith(u8, masc_s, "en")) {
        fem_s = try std.fmt.allocPrint(allocator, "{s}ne", .{masc_s});
        if (mem.endsWith(u8, masc_s, "el")) fem_s = try std.fmt.allocPrint(allocator, "{s}le", .{masc_s});
    } else if (mem.endsWith(u8, masc_s, "er")) {
        const root = masc_s[0 .. masc_s.len - 2];
        fem_s = try std.fmt.allocPrint(allocator, "{s}ère", .{root});
    } else {
        fem_s = try std.fmt.allocPrint(allocator, "{s}e", .{masc_s});
    }

    // --- Masculine Plural ---
    var masc_p: []const u8 = undefined;
    if (mem.endsWith(u8, masc_s, "s") or mem.endsWith(u8, masc_s, "x") or mem.endsWith(u8, masc_s, "z")) {
        masc_p = try allocator.dupe(u8, masc_s);
    } else if (mem.endsWith(u8, masc_s, "al")) {
        const root = masc_s[0 .. masc_s.len - 1];
        masc_p = try std.fmt.allocPrint(allocator, "{s}ux", .{root});
    } else if (mem.endsWith(u8, masc_s, "au")) {
        masc_p = try std.fmt.allocPrint(allocator, "{s}x", .{masc_s});
    } else {
        masc_p = try std.fmt.allocPrint(allocator, "{s}s", .{masc_s});
    }

    // --- Feminine Plural ---
    const fem_p = try std.fmt.allocPrint(allocator, "{s}s", .{fem_s});

    return AdjectiveForms{ .ms = masc_s, .fs = fem_s, .mp = masc_p, .fp = fem_p };
}

fn pluralizeNoun(allocator: mem.Allocator, noun: []const u8) ![]const u8 {
    if (mem.endsWith(u8, noun, "s") or mem.endsWith(u8, noun, "x") or mem.endsWith(u8, noun, "z")) {
        return try allocator.dupe(u8, noun);
    }
    if (mem.endsWith(u8, noun, "au") or mem.endsWith(u8, noun, "eu") or mem.endsWith(u8, noun, "eau")) {
        return try std.fmt.allocPrint(allocator, "{s}x", .{noun});
    }
    if (mem.endsWith(u8, noun, "al")) {
        const root = noun[0 .. noun.len - 2];
        return try std.fmt.allocPrint(allocator, "{s}aux", .{root});
    }
    return try std.fmt.allocPrint(allocator, "{s}s", .{noun});
}

// --- IO ---

fn downloadFile(allocator: mem.Allocator) !void {
    // Check if file exists
    if (fs_lib.cwd().access(FILENAME, .{})) |_| {
        std.debug.print("Fichier dictionnaire trouvé.\n", .{});
        return;
    } else |_| {}

    std.debug.print("Téléchargement du corpus ({s})...\n", .{URL});

    var client = http.Client{ .allocator = allocator };
    defer client.deinit();

    // Fix: Explicitly define the Type alias first
    const ByteArrayList = std.ArrayList(u8);
    var body = ByteArrayList.empty;
    defer body.deinit(allocator);
    var writer = std.Io.Writer.Allocating.fromArrayList(allocator, &body);

    const uri = try std.Uri.parse(URL);

    // Zig 0.15: client.fetch is the standard high-level call
    const result = try client.fetch(.{
        .location = .{ .uri = uri },
        .method = .GET,
        .response_writer = &writer.writer,
    });

    if (result.status != .ok) {
        std.debug.print("Failed to download: {}\n", .{result.status});
        return error.DownloadFailed;
    }

    if (body.items.len == 0) {
        std.debug.print("Downloaded file is empty!\n", .{});
        return error.DownloadFailed;
    }

    const file = try fs_lib.cwd().createFile(FILENAME, .{});
    defer file.close();

    try file.writeAll(body.items);
    std.debug.print("Téléchargement terminé. Taille: {} octets\n", .{body.items.len});
}

// --- MAIN ---

pub fn main() !void {
    var arena = heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    try downloadFile(allocator);

    var file = try fs_lib.cwd().openFile(FILENAME, .{});
    defer file.close();

    var reader_buf: [4096]u8 = undefined;
    var reader_pos: usize = 0;
    var reader_end: usize = 0;
    var line_buf: [4096]u8 = undefined;

    var raw_nouns = std.StringHashMap(void).init(allocator);
    var raw_verbs = std.StringHashMap(void).init(allocator);
    var raw_adjs = std.StringHashMap(void).init(allocator);

    std.debug.print("Lecture du fichier...\n", .{});

    while (true) {
        var line_len: usize = 0;
        var eof = false;
        while (line_len < line_buf.len) {
            if (reader_pos >= reader_end) {
                const n = try file.read(&reader_buf);
                if (n == 0) {
                    eof = true;
                    break;
                }
                reader_end = n;
                reader_pos = 0;
            }

            const b = reader_buf[reader_pos];
            reader_pos += 1;

            if (b == '\n') break;
            line_buf[line_len] = b;
            line_len += 1;
        }

        if (line_len == 0 and eof) break;

        const line = line_buf[0..line_len];
        var it = mem.splitScalar(u8, mem.trim(u8, line, "\r"), '\t');

        const word_opt = it.next();
        const pos_opt = it.next();
        const lemma_opt = it.next();

        if (word_opt == null or pos_opt == null or lemma_opt == null) continue;

        const word = word_opt.?;
        const pos = pos_opt.?;
        const lemma = lemma_opt.?;

        // Validation filter
        if (word.len < 4) continue;

        var is_valid_word = true;
        for (word) |c| {
            if (!std.ascii.isAlphabetic(c) and c < 128) {
                is_valid_word = false;
                break;
            }
        }
        if (!is_valid_word) continue;

        if (mem.eql(u8, pos, "NOM") and lemma.len >= 4) {
            try raw_nouns.put(try allocator.dupe(u8, lemma), {});
        } else if (mem.eql(u8, pos, "VER") and lemma.len >= 4) {
            try raw_verbs.put(try allocator.dupe(u8, lemma), {});
        } else if (mem.eql(u8, pos, "ADJ") and lemma.len >= 4) {
            try raw_adjs.put(try allocator.dupe(u8, lemma), {});
        }
    }

    std.debug.print("Noms: {} | Verbes: {} | Adjectifs: {}\n", .{ raw_nouns.count(), raw_verbs.count(), raw_adjs.count() });

    // 1. Process Nouns
    var subjects = try std.ArrayList(Subject).initCapacity(allocator, raw_nouns.count());
    var objects = try std.ArrayList(Object).initCapacity(allocator, raw_nouns.count());

    var noun_it = raw_nouns.keyIterator();
    while (noun_it.next()) |noun_ptr| {
        const noun = noun_ptr.*;
        const gender = guessGender(noun);

        // Subject (Singular)
        try subjects.append(allocator, Subject{ .word = noun, .gender = gender });

        // Object (Plural)
        const plural = try pluralizeNoun(allocator, noun);
        try objects.append(allocator, Object{ .word = plural, .gender = gender });
    }

    // 2. Process Verbs
    var final_verbs = try std.ArrayList([]const u8).initCapacity(allocator, raw_verbs.count());
    var verb_it = raw_verbs.keyIterator();
    while (verb_it.next()) |verb_ptr| {
        const lemma = verb_ptr.*;
        if (try conjugateThirdPerson(allocator, lemma)) |conj| {
            try final_verbs.append(allocator, conj);
        }
    }

    // 3. Process Adjectives
    var final_adjs = try std.ArrayList(AdjectiveForms).initCapacity(allocator, raw_adjs.count());
    var adj_it = raw_adjs.keyIterator();
    while (adj_it.next()) |adj_ptr| {
        const lemma = adj_ptr.*;
        const forms = try declineAdjective(allocator, lemma);
        try final_adjs.append(allocator, forms);
    }

    std.debug.print("\n--- RÉSULTATS ---\n", .{});
    std.debug.print("Sujets:    {}\n", .{subjects.items.len});
    std.debug.print("Verbes:    {}\n", .{final_verbs.items.len});
    std.debug.print("Objets:    {}\n", .{objects.items.len});
    std.debug.print("Adjectifs: {}\n", .{final_adjs.items.len});

    const output_file = try fs_lib.cwd().createFile(OUTPUT_FILE, .{});
    defer output_file.close();

    const final_data = FinalJson{
        .subjects = subjects.items,
        .verbs = final_verbs.items,
        .objects = objects.items,
        .adjectives = final_adjs.items,
    };

    var write_buf: [4096]u8 = undefined;
    var file_writer = output_file.writer(&write_buf);
    _ = &file_writer;
    var writer_interface = file_writer.interface;
    try json.Stringify.value(final_data, .{ .whitespace = .indent_2 }, &writer_interface);
    try writer_interface.flush();
}
