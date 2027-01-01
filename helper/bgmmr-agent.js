'use strict';
// Reads the Battlegrounds leaderboard (player, hero, place, out or not) from Hearthstone's
// Mono runtime via the exported Mono C API (name-based traversal, no hardcoded field offsets).
// Streams it to the host every 2s.

const MONO = 'libmonobdwgc-2.0.dylib';
const monoModule = Process.getModuleByName(MONO);

function exp(name) {
    let p = null;
    try { p = monoModule.findExportByName(name); } catch (e) {}
    if (!p) { try { p = Module.getGlobalExportByName(name); } catch (e) {} }
    if (!p) throw new Error('missing mono export: ' + name);
    return p;
}

const mono_get_root_domain        = new NativeFunction(exp('mono_get_root_domain'), 'pointer', []);
const mono_thread_attach          = new NativeFunction(exp('mono_thread_attach'), 'pointer', ['pointer']);
const mono_assembly_foreach       = new NativeFunction(exp('mono_assembly_foreach'), 'void', ['pointer', 'pointer']);
const mono_assembly_get_image     = new NativeFunction(exp('mono_assembly_get_image'), 'pointer', ['pointer']);
const mono_image_get_name         = new NativeFunction(exp('mono_image_get_name'), 'pointer', ['pointer']);
const mono_class_from_name        = new NativeFunction(exp('mono_class_from_name'), 'pointer', ['pointer', 'pointer', 'pointer']);
const mono_class_get_field_from_name = new NativeFunction(exp('mono_class_get_field_from_name'), 'pointer', ['pointer', 'pointer']);
const mono_class_vtable           = new NativeFunction(exp('mono_class_vtable'), 'pointer', ['pointer', 'pointer']);
const mono_field_static_get_value = new NativeFunction(exp('mono_field_static_get_value'), 'void', ['pointer', 'pointer', 'pointer']);
const mono_field_get_value        = new NativeFunction(exp('mono_field_get_value'), 'void', ['pointer', 'pointer', 'pointer']);
const mono_object_get_class       = new NativeFunction(exp('mono_object_get_class'), 'pointer', ['pointer']);
const mono_class_get_name         = new NativeFunction(exp('mono_class_get_name'), 'pointer', ['pointer']);
const mono_string_chars           = new NativeFunction(exp('mono_string_chars'), 'pointer', ['pointer']);

function classNameOf(obj) {
    if (obj.isNull()) return '';
    try { return mono_class_get_name(mono_object_get_class(obj)).readCString() || ''; }
    catch (e) { return ''; }
}

const domain = mono_get_root_domain();
mono_thread_attach(domain);

function cstr(s) { return Memory.allocUtf8String(s); }

function findImage(asmName) {
    let image = NULL;
    const cb = new NativeCallback(function (assembly) {
        try {
            const img = mono_assembly_get_image(assembly);
            if (mono_image_get_name(img).readCString() === asmName) image = img;
        } catch (e) {}
    }, 'void', ['pointer', 'pointer']);
    mono_assembly_foreach(cb, NULL);
    return image;
}

function getRefField(obj, fieldName) {
    if (obj.isNull()) return NULL;
    const field = mono_class_get_field_from_name(mono_object_get_class(obj), cstr(fieldName));
    if (field.isNull()) return NULL;
    const out = Memory.alloc(Process.pointerSize);
    mono_field_get_value(obj, field, out);
    return out.readPointer();
}

function getIntField(obj, fieldName) {
    if (obj.isNull()) return -1;
    const field = mono_class_get_field_from_name(mono_object_get_class(obj), cstr(fieldName));
    if (field.isNull()) return -1;
    const out = Memory.alloc(4);
    mono_field_get_value(obj, field, out);
    return out.readS32();
}

function monoStringToJs(str) {
    if (str.isNull()) return null;
    const chars = mono_string_chars(str);
    const lenField = mono_class_get_field_from_name(mono_object_get_class(str), cstr('length'));
    let len = 0;
    if (!lenField.isNull()) {
        const out = Memory.alloc(4);
        mono_field_get_value(str, lenField, out);
        len = out.readS32();
    }
    if (len <= 0 || len > 256) return chars.readUtf16String();
    return chars.readUtf16String(len);
}

// C# List<T>: backing array _items, logical count _size; return element object pointers.
function listElements(listObj) {
    const result = [];
    if (listObj.isNull()) return result;
    const items = getRefField(listObj, '_items');
    const size = getIntField(listObj, '_size');
    if (items.isNull() || size <= 0 || size > 64) return result;
    const ELT0 = 32; // MonoArray header on 64-bit
    for (let i = 0; i < size; i++) {
        result.push(items.add(ELT0 + i * Process.pointerSize).readPointer());
    }
    return result;
}

// Everything that collect() reads by name. If a game patch removes one of these, no player
// name can be read, and the app must tell the user instead of waiting for a match.
const REQUIRED = [
    ['PlayerLeaderboardManager', 's_instance'],
    ['PlayerLeaderboardManager', 'm_teams'],
    ['PlayerLeaderboardTeam', 'm_playerLeaderboardCards'],
    ['PlayerLeaderboardCard', 'm_overlay'],
    ['PlayerLeaderboardPlayerOverlay', 'm_heroActor'],
    ['PlayerLeaderboardMainCardActor', 'm_playerNameText'],
];

function findMissing(image) {
    for (const [cls, field] of REQUIRED) {
        const klass = mono_class_from_name(image, cstr(''), cstr(cls));
        if (klass.isNull()) return cls;
        if (mono_class_get_field_from_name(klass, cstr(field)).isNull()) return cls + '.' + field;
    }
    return null;
}

function staticRef(image, namespace, className, fieldName) {
    const klass = mono_class_from_name(image, cstr(namespace), cstr(className));
    if (klass.isNull()) return NULL;
    const field = mono_class_get_field_from_name(klass, cstr(fieldName));
    if (field.isNull()) return NULL;
    const out = Memory.alloc(Process.pointerSize);
    mono_field_static_get_value(mono_class_vtable(domain, klass), field, out);
    return out.readPointer();
}

function singleton(image, className) { return staticRef(image, '', className, 's_instance'); }

// Values of a map with reference keys and values: .NET's Dictionary, or Blizzard's Map.
function mapValues(map) {
    const result = [];
    if (map.isNull()) return result;
    let slots = getRefField(map, '_entries');
    let used = '_count', stride = 24, offset = 16;      // entry: hash, next, key, value
    if (slots.isNull()) {
        slots = getRefField(map, 'valueSlots');
        used = 'touchedSlots'; stride = 8; offset = 0;
    }
    if (slots.isNull()) return result;
    const length = slots.add(24).readU32();             // MonoArray.max_length
    const count = Math.min(getIntField(map, used), length, 4096);
    for (let i = 0; i < count; i++) {
        const value = slots.add(32 + i * stride + offset).readPointer();
        if (!value.isNull()) result.push(value);
    }
    return result;
}

// The user's own ratings, from the game's cache of server data. The public leaderboard
// lists only ratings from 8000 up. They change only between matches, so read them rarely.
let ratings = null;
let ratingTicks = 0;
function ownRatings() {
    if (ratingTicks-- > 0) return ratings;
    ratingTicks = 10;
    try {
        const image = findImage('Blizzard.T5.ServiceLocator');
        if (image.isNull()) return ratings;
        const locator = staticRef(image, 'Blizzard.T5.Services', 'ServiceManager', 's_runtimeServices');
        for (const info of mapValues(getRefField(locator, 'm_services'))) {
            const service = getRefField(info, '<Service>k__BackingField');
            if (classNameOf(service) !== 'NetCache') continue;
            for (const entry of mapValues(getRefField(service, 'm_netCache'))) {
                if (classNameOf(entry) !== 'NetCacheBaconRatingInfo') continue;
                ratings = { solo: getIntField(entry, '<Rating>k__BackingField'),
                            duos: getIntField(entry, '<DuosRating>k__BackingField') };
            }
            break;
        }
    } catch (e) {}
    return ratings;
}

// The user's own BattleTag name, so that the app can mark or hide them in the list.
let me = null;
function ownName(image) {
    if (me) return me;
    try {
        let obj = singleton(image, 'BnetPresenceMgr');
        for (const f of ['m_myPlayer', 'm_account', 'm_battleTag', 'm_name']) obj = getRefField(obj, f);
        me = monoStringToJs(obj) || null;
    } catch (e) {}
    return me;
}

// Names of cards in the language of the game, by card id. The game's card table has tens of
// thousands of entries, so look for all unknown ids in one pass, and not again soon if one is missing.
const cardNames = {};
let cardWait = 0;
function findCardNames(image, ids) {
    const wanted = new Set(ids.filter(id => id && !(id in cardNames)));
    if (wanted.size === 0 || cardWait-- > 0) return;
    cardWait = 15;
    try {
        const cards = getRefField(staticRef(image, '', 'GameDbf', 's_index'), 'm_cardsByCardId');   // Blizzard's Map
        const keys = getRefField(cards, 'keySlots'), values = getRefField(cards, 'valueSlots');
        if (keys.isNull() || values.isNull()) return;
        const lengths = new Set([...wanted].map(id => id.length));
        const count = Math.min(getIntField(cards, 'touchedSlots'), keys.add(24).readU32(), 200000);
        for (let i = 0; i < count && wanted.size > 0; i++) {
            const key = keys.add(32 + i * Process.pointerSize).readPointer();
            if (key.isNull()) continue;
            const length = key.add(16).readS32();                       // MonoString: length, then characters
            if (!lengths.has(length)) continue;
            const id = key.add(20).readUtf16String(length);
            if (!wanted.delete(id)) continue;
            const record = values.add(32 + i * Process.pointerSize).readPointer();
            for (const f of ['m_shortName', 'm_name']) {
                const text = monoStringToJs(getRefField(getRefField(record, f), 'm_currentLocaleValue'));
                if (text) { cardNames[id] = text; break; }
            }
        }
        if (wanted.size === 0) cardWait = 0;
    } catch (e) {}
}

// True when the hero has no health left. This reads the values that the game shows, not the
// "real time" ones: those know the result of a fight before the player sees it.
function isOut(hero) {
    const HEALTH = 45, DAMAGE = 44, ARMOR = 292;
    try {
        const values = getRefField(getRefField(hero, 'm_tags'), 'm_values');        // Dictionary<int, int>
        const entries = getRefField(values, '_entries');
        if (entries.isNull()) return false;
        const count = Math.min(getIntField(values, '_count'), entries.add(24).readU32(), 4096);
        if (count <= 0) return false;
        const e = new Int32Array(entries.add(32).readByteArray(count * 16));        // entry: hash, next, key, value
        const tag = {};
        for (let i = 0; i < e.length; i += 4) if (e[i] >= 0) tag[e[i + 2]] = e[i + 3];
        return tag[HEALTH] > 0 && tag[HEALTH] + (tag[ARMOR] || 0) - (tag[DAMAGE] || 0) <= 0;
    } catch (e) { return false; }
}

let missing;            // undefined until the game code is loaded
function collect() {
    const players = [];
    const empty = { players: players, mode: 'unknown' };
    const image = findImage('Assembly-CSharp');
    if (image.isNull()) return empty;
    if (missing === undefined) missing = findMissing(image);
    if (missing) empty.problem = 'missing ' + missing;
    const instance = singleton(image, 'PlayerLeaderboardManager');
    if (instance.isNull()) return empty;

    const teams = getRefField(instance, 'm_teams');
    let mode = 'unknown';
    let place = 0;          // the game keeps the teams in the order that it shows on the left
    for (const team of listElements(teams)) {
        place++;
        const cn = classNameOf(team);
        if (cn.indexOf('Duo') >= 0) mode = 'duos';
        else if (cn.indexOf('Solo') >= 0 && mode === 'unknown') mode = 'solo';
        const cards = getRefField(team, 'm_playerLeaderboardCards');
        for (const tile of listElements(cards)) {
            const overlay = getRefField(tile, 'm_overlay');
            const heroActor = getRefField(overlay, 'm_heroActor');
            const nameText = getRefField(heroActor, 'm_playerNameText');
            let str = NULL;
            for (const f of ['m_Text', 'm_text', 'text']) {
                str = getRefField(nameText, f);
                if (!str.isNull()) break;
            }
            const nm = monoStringToJs(str);
            if (!nm) continue;
            const hero = getRefField(tile, 'm_playerHeroEntity');
            players.push({ name: nm, place: place, card: monoStringToJs(getRefField(hero, 'm_cardIdInternal')), out: isOut(hero) });
        }
    }
    findCardNames(image, players.map(p => p.card));
    for (const p of players) p.hero = cardNames[p.card];
    const result = { players: players, mode: mode, me: ownName(image), ratings: ownRatings() };
    if (missing && players.length === 0) result.problem = empty.problem;
    return result;
}

let failures = 0;

function tick() {
    try {
        const r = collect();
        failures = 0;
        send({ type: 'state', players: r.players, mode: r.mode, me: r.me, ratings: r.ratings, problem: r.problem });
    } catch (e) {
        send({ type: 'error', error: '' + e });
        // One failed read is normal while the game changes the list. Many in a row are not.
        if (++failures >= 5) send({ type: 'state', players: [], mode: 'unknown', problem: '' + e });
    }
}

tick();
setInterval(tick, 2000);
