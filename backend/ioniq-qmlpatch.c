/*
 * ioniq-qmlpatch.c - Zero-dependency, anchor-verified on-car QML patcher for Gen5W_L (eco3.0).
 *
 * Patches stock read-only firmware QML files on the head unit into /rw_data/ioniqapp/qml
 * so release bundles & public USB zips contain ZERO proprietary Hyundai/LG files, build
 * anywhere (including GitHub Actions CI without a firmware dump), and support multiple
 * Gen5W_L firmware versions (260128, 260820, etc.) while failing closed on anchor mismatch.
 *
 * Usage:
 *   ioniq-qmlpatch <AppHomeScreen_qml_eco3.0_dir> <out_dir> \
 *                  [AppStandbyClock_qml_eco3.0_dir] [Statusbar_qml_eco3.0_dir] [ui_base_url]
 *   ioniq-qmlpatch --split <AssistantWindow_components_dir> <ElectricityUseWidget_qml_dir> <out_dir>
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

/* ---- Minimal FIPS 180-4 SHA-256 -------------------------------------------- */
typedef struct {
    uint32_t state[8];
    uint64_t bitcount;
    uint8_t buffer[64];
} Sha256Ctx;

static const uint32_t K256[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
    0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
    0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
    0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
    0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
    0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
};

static uint32_t rotr32(uint32_t x, uint32_t n) {
    return (x >> n) | (x << (32u - n));
}

static void sha256_transform(Sha256Ctx *ctx, const uint8_t data[64]) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++) {
        w[i] = ((uint32_t)data[i * 4] << 24) |
               ((uint32_t)data[i * 4 + 1] << 16) |
               ((uint32_t)data[i * 4 + 2] << 8) |
               ((uint32_t)data[i * 4 + 3]);
    }
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = rotr32(w[i - 15], 7) ^ rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3);
        uint32_t s1 = rotr32(w[i - 2], 17) ^ rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = ctx->state[0], b = ctx->state[1], c = ctx->state[2], d = ctx->state[3];
    uint32_t e = ctx->state[4], f = ctx->state[5], g = ctx->state[6], h = ctx->state[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t temp1 = h + S1 + ch + K256[i] + w[i];
        uint32_t S0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t temp2 = S0 + maj;
        h = g; g = f; f = e; e = d + temp1;
        d = c; c = b; b = a; a = temp1 + temp2;
    }
    ctx->state[0] += a; ctx->state[1] += b; ctx->state[2] += c; ctx->state[3] += d;
    ctx->state[4] += e; ctx->state[5] += f; ctx->state[6] += g; ctx->state[7] += h;
}

static void sha256_bytes(const uint8_t *data, size_t len, char hex_out[65]) {
    Sha256Ctx ctx;
    ctx.state[0] = 0x6a09e667u; ctx.state[1] = 0xbb67ae85u;
    ctx.state[2] = 0x3c6ef372u; ctx.state[3] = 0xa54ff53au;
    ctx.state[4] = 0x510e527fu; ctx.state[5] = 0x9b05688cu;
    ctx.state[6] = 0x1f83d9abu; ctx.state[7] = 0x5be0cd19u;
    ctx.bitcount = 0;

    size_t idx = 0;
    while (len > 0) {
        size_t take = 64 - idx;
        if (take > len) take = len;
        memcpy(ctx.buffer + idx, data, take);
        idx += take;
        data += take;
        len -= take;
        ctx.bitcount += (uint64_t)take * 8u;
        if (idx == 64) {
            sha256_transform(&ctx, ctx.buffer);
            idx = 0;
        }
    }
    ctx.buffer[idx++] = 0x80u;
    if (idx > 56) {
        memset(ctx.buffer + idx, 0, 64 - idx);
        sha256_transform(&ctx, ctx.buffer);
        idx = 0;
    }
    memset(ctx.buffer + idx, 0, 56 - idx);
    for (int i = 0; i < 8; i++) {
        ctx.buffer[63 - i] = (uint8_t)(ctx.bitcount >> (i * 8));
    }
    sha256_transform(&ctx, ctx.buffer);

    static const char *hx = "0123456789abcdef";
    for (int i = 0; i < 8; i++) {
        uint32_t v = ctx.state[i];
        hex_out[i * 8 + 0] = hx[(v >> 28) & 0xf];
        hex_out[i * 8 + 1] = hx[(v >> 24) & 0xf];
        hex_out[i * 8 + 2] = hx[(v >> 20) & 0xf];
        hex_out[i * 8 + 3] = hx[(v >> 16) & 0xf];
        hex_out[i * 8 + 4] = hx[(v >> 12) & 0xf];
        hex_out[i * 8 + 5] = hx[(v >> 8) & 0xf];
        hex_out[i * 8 + 6] = hx[(v >> 4) & 0xf];
        hex_out[i * 8 + 7] = hx[v & 0xf];
    }
    hex_out[64] = '\0';
}

/* ---- File & String Helpers ------------------------------------------------- */
static int file_exists(const char *path) {
    struct stat st;
    return stat(path, &st) == 0 && S_ISREG(st.st_mode);
}

static int mkdir_p(const char *dir) {
    char tmp[1024];
    size_t len = strlen(dir);
    if (len == 0 || len >= sizeof(tmp)) return -1;
    memcpy(tmp, dir, len + 1);
    if (tmp[len - 1] == '/') tmp[len - 1] = '\0';
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return -1;
            *p = '/';
        }
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return -1;
    return 0;
}

static char *read_entire_file(const char *path, size_t *out_len) {
    FILE *fp = fopen(path, "rb");
    if (!fp) {
        fprintf(stderr, "ERROR: Missing firmware QML file: %s (%s)\n", path, strerror(errno));
        return NULL;
    }
    if (fseek(fp, 0, SEEK_END) != 0) { fclose(fp); return NULL; }
    long sz = ftell(fp);
    if (sz < 0 || sz > 16 * 1024 * 1024) { fclose(fp); return NULL; }
    if (fseek(fp, 0, SEEK_SET) != 0) { fclose(fp); return NULL; }
    char *buf = (char *)malloc((size_t)sz + 1);
    if (!buf) { fclose(fp); return NULL; }
    size_t rd = fread(buf, 1, (size_t)sz, fp);
    fclose(fp);
    if (rd != (size_t)sz) { free(buf); return NULL; }
    buf[sz] = '\0';
    if (out_len) *out_len = (size_t)sz;
    return buf;
}

static int write_entire_file(const char *path, const char *data, size_t len) {
    char tmp[1024];
    if (snprintf(tmp, sizeof(tmp), "%s.tmp", path) >= (int)sizeof(tmp)) return -1;
    FILE *fp = fopen(tmp, "wb");
    if (!fp) {
        fprintf(stderr, "ERROR: Cannot write %s: %s\n", tmp, strerror(errno));
        return -1;
    }
    if (len > 0 && fwrite(data, 1, len, fp) != len) {
        fclose(fp);
        remove(tmp);
        return -1;
    }
    if (fclose(fp) != 0) {
        remove(tmp);
        return -1;
    }
    chmod(tmp, 0644);
    if (rename(tmp, path) != 0) {
        remove(tmp);
        return -1;
    }
    return 0;
}

static int count_substr(const char *hay, const char *needle) {
    size_t nlen = strlen(needle);
    if (nlen == 0) return 0;
    int cnt = 0;
    const char *p = hay;
    while ((p = strstr(p, needle)) != NULL) {
        cnt++;
        p += nlen;
    }
    return cnt;
}

static char *replace_exact(char *src, const char *old_s, const char *new_s,
                           int expected_count, const char *label) {
    if (!src) return NULL;
    int cnt = count_substr(src, old_s);
    if (cnt != expected_count) {
        fprintf(stderr, "ERROR: Anchor mismatch for %s: expected %d occurrence(s), found %d\n",
                label, expected_count, cnt);
        free(src);
        return NULL;
    }
    size_t slen = strlen(src);
    size_t olen = strlen(old_s);
    size_t nlen = strlen(new_s);
    size_t out_cap = slen + (size_t)cnt * (nlen > olen ? (nlen - olen) : 0) + 1;
    char *out = (char *)malloc(out_cap);
    if (!out) { free(src); return NULL; }

    char *w = out;
    const char *r = src;
    const char *hit;
    while ((hit = strstr(r, old_s)) != NULL) {
        size_t chunk = (size_t)(hit - r);
        memcpy(w, r, chunk);
        w += chunk;
        memcpy(w, new_s, nlen);
        w += nlen;
        r = hit + olen;
    }
    size_t tail = strlen(r);
    memcpy(w, r, tail);
    w += tail;
    *w = '\0';
    free(src);
    return out;
}

static char *replace_last_brace(char *src, const char *append_block, int keep_tail_from_brace,
                                const char *label) {
    if (!src) return NULL;
    size_t len = strlen(src);
    size_t end = len;
    if (keep_tail_from_brace) {
        while (end > 0 && (src[end - 1] == ' ' || src[end - 1] == '\t' ||
                           src[end - 1] == '\r' || src[end - 1] == '\n')) {
            end--;
        }
    }
    long idx = -1;
    for (long i = (long)end - 1; i >= 0; i--) {
        if (src[i] == '}') { idx = i; break; }
    }
    if (idx < 0) {
        fprintf(stderr, "ERROR: No closing brace in %s\n", label);
        free(src);
        return NULL;
    }
    size_t alen = strlen(append_block);
    size_t tlen = keep_tail_from_brace ? (len - (size_t)idx) : 0;
    char *out = (char *)malloc((size_t)idx + alen + tlen + 1);
    if (!out) { free(src); return NULL; }
    memcpy(out, src, (size_t)idx);
    memcpy(out + idx, append_block, alen);
    if (tlen > 0) memcpy(out + idx + alen, src + idx, tlen);
    out[(size_t)idx + alen + tlen] = '\0';
    free(src);
    return out;
}

/* ---- Add-ons: extra Home tiles from <addons_dir>/<id>/addon.conf (docs/ADDONS.md) ---------
 * Without add-ons the patched QML is exactly the same as before. A folder that is not right is
 * skipped with a warning, so it can never take the Home screen down. */
#define MAX_ADDONS 4
static int g_addons;
static char g_addon_list[4096]; /* QML list: [{ name, icon, page }, ...] */

static int cmp_str(const void *a, const void *b) { return strcmp((const char *)a, (const char *)b); }

static int addon_value(const char *conf, const char *key, char *out, size_t n) {
    size_t klen = strlen(key);
    for (const char *p = conf; p && *p; p = strchr(p, '\n') ? strchr(p, '\n') + 1 : NULL) {
        if (strncmp(p, key, klen) != 0 || p[klen] != '=') continue;
        p += klen + 1;
        size_t len = strcspn(p, "\r\n");
        if (len == 0 || len >= n) return 0;
        memcpy(out, p, len);
        out[len] = '\0';
        return 1;
    }
    return 0;
}

static int plain_name(const char *s) {
    if (!s[0] || s[0] == '.') return 0;
    return s[strspn(s, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")] == '\0';
}

static int label_ok(const char *s) {
    for (; *s; s++)
        if ((unsigned char)*s < 0x20 || *s == 0x7F || strchr("\"\\<>&", *s)) return 0;
    return 1;
}

static void load_addons(const char *dir) {
    static char ids[32][64];
    int n = 0;
    DIR *d = opendir(dir);
    if (!d) return;
    for (struct dirent *e; n < 32 && (e = readdir(d));)
        if (plain_name(e->d_name) && strlen(e->d_name) < sizeof(ids[0])) strcpy(ids[n++], e->d_name);
    closedir(d);
    qsort(ids, (size_t)n, sizeof(ids[0]), cmp_str);

    size_t used = 0;
    for (int i = 0; i < n; i++) {
        char path[512], page_path[512], icon_path[512], name[49], page[49], icon[49];
        snprintf(path, sizeof(path), "%s/%s/addon.conf", dir, ids[i]);
        if (!file_exists(path)) continue;
        size_t len = 0;
        char *conf = read_entire_file(path, &len);
        int ok = conf && addon_value(conf, "NAME", name, sizeof(name)) && label_ok(name) &&
                 addon_value(conf, "PAGE", page, sizeof(page)) && plain_name(page) &&
                 addon_value(conf, "ICON", icon, sizeof(icon)) && plain_name(icon);
        free(conf);
        if (ok) {
            snprintf(page_path, sizeof(page_path), "%s/%s/%s", dir, ids[i], page);
            snprintf(icon_path, sizeof(icon_path), "%s/%s/%s", dir, ids[i], icon);
            ok = file_exists(page_path) && file_exists(icon_path);
        }
        if (!ok || g_addons == MAX_ADDONS) {
            fprintf(stderr, "WARN: add-on %s skipped (%s)\n", ids[i], ok ? "too many" : "addon.conf or its files are not right");
            continue;
        }
        int w = snprintf(g_addon_list + used, sizeof(g_addon_list) - used,
                         "%s{ name: \"%s\", icon: \"file://%s\", page: \"file://%s\" }",
                         g_addons ? ", " : "[", name, icon_path, page_path);
        if (w <= 0 || used + (size_t)w + 2 > sizeof(g_addon_list)) { g_addon_list[used] = '\0'; break; }
        used += (size_t)w;
        g_addons++;
        printf("  add-on: %s\n", ids[i]);
    }
    if (g_addons) strcpy(g_addon_list + used, "]");
}

/* Both functions below work on the output of patch_menu_page() and patch_home_main() */
static char *add_addons_menu(char *src, const char *ui_base) {
    char props[sizeof(g_addon_list) + 1024];
    char icon_old[512], icon_new[512];
    snprintf(props, sizeof(props),
        "    property int ioniqTermSlot: -1\n"
        "    property var ioniqAddons: %s\n"
        "    property var ioniqFree: []\n"
        "    function ioniqSetFree(i, free) {\n"
        "        var l = ioniqFree.filter(function(n) { return n !== i; });\n"
        "        if (free) l.push(i);\n"
        "        ioniqFree = l.sort(function(a, b) { return a - b; });\n"
        "    }\n"
        "    function ioniqAddonAt(i) {\n"
        "        var k = ioniqFree.filter(function(n) { return n !== ioniqControlSlot && n !== ioniqTermSlot; }).indexOf(i);\n"
        "        return k < ioniqAddons.length ? k : -1;\n"
        "    }\n",
        g_addon_list);
    src = replace_exact(src, "    property int ioniqTermSlot: -1\n", props, 1, "add-ons: menu properties");
    src = replace_exact(
        src,
        "        Component.onCompleted: {\n"
        "            if (root.enableIoniqControlTile && ",
        "        property bool isFree: root.enableIoniqControlTile && !(model.visible === true)\n"
        "        property int addonIndex: isFree ? root.ioniqAddonAt(index) : -1\n"
        "        property var addon: addonIndex >= 0 ? root.ioniqAddons[addonIndex] : null\n"
        "        onIsFreeChanged: root.ioniqSetFree(index, isFree)\n"
        "        Component.onCompleted: {\n"
        "            root.ioniqSetFree(index, isFree)\n"
        "            if (root.enableIoniqControlTile && ",
        1, "add-ons: menu delegate");
    src = replace_exact(src, "itemContent.isCustomTile || itemContent.isTermTile\n",
                        "itemContent.isCustomTile || itemContent.isTermTile || itemContent.addon !== null\n", 2, "add-ons: tile visible");
    snprintf(icon_old, sizeof(icon_old), "source: \"%s/\" + root.ioniqIconFile(itemContent.isTermTile)\n", ui_base);
    snprintf(icon_new, sizeof(icon_new), "source: itemContent.addon ? itemContent.addon.icon : \"%s/\" + root.ioniqIconFile(itemContent.isTermTile)\n", ui_base);
    src = replace_exact(src, icon_old, icon_new, 1, "add-ons: tile icon");
    src = replace_exact(src, "text: root.ioniqTileName(itemContent.isTermTile)\n",
                        "text: itemContent.addon ? itemContent.addon.name : root.ioniqTileName(itemContent.isTermTile)\n", 1, "add-ons: tile text");
    return replace_exact(src, "root.itemClicked(itemContent.isTermTile ? ",
                         "root.itemClicked(itemContent.addon ? 99010 + itemContent.addonIndex : itemContent.isTermTile ? ", 1, "add-ons: tile click");
}

static char *add_addons_home(char *src) {
    char props[sizeof(g_addon_list) + 256], room[256];
    snprintf(props, sizeof(props),
        "    property bool ioniqTerminalOpen: false\n"
        "    property int ioniqAddonOpen: -1\n"
        "    property var ioniqAddons: %s\n",
        g_addon_list);
    src = replace_exact(src, "    property bool ioniqTerminalOpen: false\n", props, 1, "add-ons: home properties");
    src = replace_exact(src, "  ioniqTerminalOpen = false\n", "  ioniqTerminalOpen = false; ioniqAddonOpen = -1\n", 7, "add-ons: close");
    src = replace_exact(src, "  ioniqTerminalOpen = true\n", "  ioniqTerminalOpen = true; ioniqAddonOpen = -1\n", 3, "add-ons: terminal");
    src = replace_exact(
        src,
        "                        } else if (_itemID === 99002) {\n",
        "                        } else if (_itemID >= 99010 && _itemID < 99010 + ioniqAddons.length) {\n"
        "                            ioniqControlOpen = false\n"
        "                            ioniqTerminalOpen = false\n"
        "                            ioniqAddonOpen = _itemID - 99010\n"
        "                        } else if (_itemID === 99002) {\n",
        3, "add-ons: open");
    snprintf(room, sizeof(room), "ioniqCountEmptySlots(index - 1) < %d && ioniqCountEmptySlots(index) >= %d", 2 + g_addons, 2 + g_addons);
    src = replace_exact(src, "ioniqCountEmptySlots(index - 1) < 2 && ioniqCountEmptySlots(index) >= 2", room, 1, "add-ons: room for the tiles");
    src = replace_exact(src, "!ioniqTerminalOpen && ", "!ioniqTerminalOpen && ioniqAddonOpen < 0 && ", 1, "add-ons: star key timer");
    return replace_exact(
        src,
        "    Loader {\n"
        "        id: ioniqTerminalLoader\n",
        "    Loader {\n"
        "        id: ioniqAddonLoader\n"
        "        anchors.fill: parent\n"
        "        z: 9999\n"
        "        active: ioniqAddonOpen >= 0\n"
        "        visible: ioniqAddonOpen >= 0\n"
        "        source: ioniqAddonOpen >= 0 ? ioniqAddons[ioniqAddonOpen].page : \"\"\n"
        "    }\n"
        "\n"
        "    Connections {\n"
        "        target: ioniqAddonLoader.item\n"
        "        ignoreUnknownSignals: true\n"
        "        onCloseRequested: ioniqAddonOpen = -1\n"
        "    }\n"
        "\n"
        "    Loader {\n"
        "        id: ioniqTerminalLoader\n",
        1, "add-ons: loader");
}

/* ---- 1. QMenuPageNoDrag.qml ------------------------------------------------ */
static char *patch_menu_page(char *src, const char *ui_base) {
    src = replace_exact(
        src,
        "    property var pageModel\n",
        "    property var pageModel\n"
        "    property bool enableIoniqControlTile: false\n"
        /* Active brand passed down from QHMI_HomeScreenMain_Advanced to swap tile icon & label live */
        "    property string ioniqBrand: \"hyundai\"\n"
        "    // Icons and name of the two tiles. Hyundai's blue 3D theme (new2.0, started with -gui:1) has its own set.\n"
        "    property string ioniqModel: \"\"\n"
        "    property string ioniqLang: \"en\"\n"
        "    property bool ioniqGenesis: Qt.application.arguments.indexOf(\"-gui:2\") >= 0\n"
        "    property bool ioniqNew2: Qt.application.arguments.indexOf(\"-gui:1\") >= 0\n"
        "    function ioniqIconFile(isTerm) {\n"
        "        var skin = ioniqBrand === \"genesis\" ? \"genesis\" : ioniqBrand === \"kia_blue\" ? \"kia_night\" : ioniqBrand === \"kia\" ? \"kia\" : ioniqNew2 ? \"new2\" : \"hyundai\"\n"
        "        if (ioniqGenesis) skin = \"genesis\"\n"
        "        if (skin === \"new2\" && !isTerm && ioniqModel === \"elantra\") skin = \"new2_elantra\"\n"
        "        return \"icon_ioniq_\" + (isTerm ? \"terminal_\" : \"control_\") + skin + \".png\"\n"
        "    }\n"
        "    function ioniqTileName(isTerm) {\n"
        "        if (isTerm) return \"Terminal\"\n"
        "        var pfx = (ioniqGenesis || ioniqBrand === \"genesis\") ? \"Genesis\" : (ioniqBrand === \"kia\" || ioniqBrand === \"kia_blue\") ? \"Kia\" : ioniqNew2 ? \"Hyundai\" : \"IONIQ\"\n"
        "        var tpls = { da: \"%1 Kontrol\", de: \"%1 Steuerung\", es: \"Control %1\", fr: \"Contrôle %1\", it: \"Controllo %1\", pl: \"Sterowanie %1\", sk: \"Ovládanie %1\", sv: \"%1 Kontroll\", tr: \"%1 Kontrol\", zh: \"%1 控制\" }\n"
        "        return (tpls[ioniqLang] || \"%1 Control\").replace(\"%1\", pfx)\n"
        "    }\n"
        "    property int ioniqControlSlot: -1\n"
        "    property int ioniqTermSlot: -1\n"
        "    function recomputeIoniqSlots() {\n"
        "        ioniqControlSlot = -1;\n"
        "        ioniqTermSlot = -1;\n"
        "        if (!enableIoniqControlTile || !pageModel) return;\n"
        "        var cnt = 0;\n"
        "        if (typeof pageModel.count === \"number\") cnt = pageModel.count;\n"
        "        else if (typeof pageModel.length === \"number\") cnt = pageModel.length;\n"
        "        for (var i = 0; i < cnt; i++) {\n"
        "            var it = (typeof pageModel.get === \"function\") ? pageModel.get(i) : pageModel[i];\n"
        "            var vis = (it && it.visible === true);\n"
        "            if (!vis) {\n"
        "                if (ioniqControlSlot === -1) ioniqControlSlot = i;\n"
        "                else if (ioniqTermSlot === -1) { ioniqTermSlot = i; break; }\n"
        "            }\n"
        "        }\n"
        "    }\n"
        "    onPageModelChanged: recomputeIoniqSlots()\n"
        "    onEnableIoniqControlTileChanged: recomputeIoniqSlots()\n",
        1,
        "QMenuPageNoDrag.pageModel"
    );
    if (!src) return NULL;

    char tile_repl[8192];
    int n = snprintf(
        tile_repl, sizeof(tile_repl),
        "        property bool atPressState: true\n"
        "        property bool isCustomTile: root.enableIoniqControlTile && !(model.visible === true) && (root.ioniqControlSlot === index)\n"
        "        property bool isTermTile: root.enableIoniqControlTile && !(model.visible === true) && (root.ioniqTermSlot === index)\n"
        "        Component.onCompleted: {\n"
        "            if (root.enableIoniqControlTile && !(model.visible === true)) {\n"
        "                if (root.ioniqControlSlot === -1 || index < root.ioniqControlSlot) {\n"
        "                    if (root.ioniqControlSlot !== -1 && (root.ioniqTermSlot === -1 || root.ioniqControlSlot < root.ioniqTermSlot)) {\n"
        "                        root.ioniqTermSlot = root.ioniqControlSlot;\n"
        "                    }\n"
        "                    root.ioniqControlSlot = index;\n"
        "                } else if (index !== root.ioniqControlSlot && (root.ioniqTermSlot === -1 || index < root.ioniqTermSlot)) {\n"
        "                    root.ioniqTermSlot = index;\n"
        "                }\n"
        "            }\n"
        "        }\n"
        "\n"
        "        Item {\n"
        "            id: ioniqControlTile\n"
        "            anchors.fill: parent\n"
        "            visible: itemContent.isCustomTile || itemContent.isTermTile\n"
        "            z: 20\n"
        "\n"
        "            Q_ThemeImage {\n"
        "                anchors.centerIn: parent\n"
        "                visible: typeof defineModel !== \"undefined\" && !!defineModel.home_bg_icon_n\n"
        "                themeSource: (typeof defineModel !== \"undefined\" && defineModel.home_bg_icon_n) ? defineModel.home_bg_icon_n : \"\"\n"
        "            }\n"
        "\n"
        "            Q_ThemeImage {\n"
        "                anchors.fill: parent\n"
        "                themeSource: root.imageP\n"
        "                fillMode: Image.TileHorizontally\n"
        "                visible: customTileMa.pressed && customTileMa.containsMouse\n"
        "            }\n"
        "\n"
        "            Image {\n"
        "                id: customTileIcon\n"
        "                anchors.top: parent.top\n"
        "                anchors.topMargin: 51\n"
        "                anchors.horizontalCenter: parent.horizontalCenter\n"
        "                width: 99\n"
        "                height: 99\n"
        "                smooth: true\n"
        "                source: \"%s/\" + root.ioniqIconFile(itemContent.isTermTile)\n"
        "            }\n"
        "\n"
        "            QText {\n"
        "                anchors.horizontalCenter: parent.horizontalCenter\n"
        "                anchors.verticalCenter: customTileIcon.bottom\n"
        "                anchors.verticalCenterOffset: 38\n"
        "                width: parent.width - 10\n"
        "                horizontalAlignment: Text.AlignHCenter\n"
        "                verticalAlignment: Text.AlignVCenter\n"
        "                color: HomeThemeHelper.normalTextColor\n"
        "                font.pixelSize: 39\n"
        "                lineHeightMode: Text.FixedHeight\n"
        "                lineHeight: 39\n"
        "                text: root.ioniqTileName(itemContent.isTermTile)\n"
        "            }\n"
        "\n"
        "            MouseArea {\n"
        "                id: customTileMa\n"
        "                anchors.fill: parent\n"
        "                enabled: itemContent.isCustomTile || itemContent.isTermTile\n"
        "                onClicked: {\n"
        "                    QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_HOME_SOUND_BEEP_PLAY)\n"
        "                    root.itemClicked(itemContent.isTermTile ? 99002 : 99001, false)\n"
        "                }\n"
        "            }\n"
        "        }\n",
        ui_base
    );
    if (n <= 0 || n >= (int)sizeof(tile_repl)) { free(src); return NULL; }

    return replace_exact(
        src,
        "        property bool atPressState: true\n",
        tile_repl,
        1,
        "QMenuPageNoDrag.delegate"
    );
}

/* ---- 2. QHMI_HomeScreenMain_Advanced.qml ----------------------------------- */
static char *patch_home_main(char *src, const char *ui_base) {
    src = replace_exact(
        src,
        "QRootScreen {\n",
        "QRootScreen {\n"
        "    property bool ioniqControlOpen: false\n"
        "    property bool ioniqTerminalOpen: false\n"
        /* Cached brand state (hyundai | kia) mirrored from /rw_data/ioniqapp/brand and /api/starkey/poll */
        "    property string ioniqHomeBrand: \"hyundai\"\n"
        "    property string ioniqHomeModel: \"\"\n"
        "    property string ioniqHomeLang: \"en\"\n"
        "    function ioniqRefreshModel() {\n"
        "        var xhr = new XMLHttpRequest()\n"
        "        xhr.onreadystatechange = function() {\n"
        "            if (xhr.readyState === XMLHttpRequest.DONE) ioniqHomeModel = (\"\" + xhr.responseText).replace(/\\s+/g, \"\")\n"
        "        }\n"
        "        try { xhr.open(\"GET\", \"file:///rw_data/ioniqapp/model\", true); xhr.send(null) } catch (e) {}\n"
        "    }\n"
        "    function ioniqRefreshLang() {\n"
        "        var xhr = new XMLHttpRequest()\n"
        "        xhr.onreadystatechange = function() {\n"
        "            if (xhr.readyState !== XMLHttpRequest.DONE) return\n"
        "            var m = (\"\" + xhr.responseText).match(/^LANG=([a-z]{2})\\s*$/m)\n"
        "            var l = m ? m[1] : (ioniqDetectCarLang() || \"en\")\n"
        "            if (/^[a-z]{2}$/.test(l)) ioniqHomeLang = l\n"
        "        }\n"
        "        try { xhr.open(\"GET\", \"file:///rw_data/ioniqapp/settings.conf\", true); xhr.send(null) } catch (e) {}\n"
        "    }\n"
        /* Stops the 650ms Home Screen poll completely when neither Star mode is armed */
        "    property bool ioniqStarArmed: true\n"
        "    property int ioniqStarLastCount: -1\n"
        "    property bool ioniqStarOld: false\n"
        "    property var ioniqStarXhr: null\n"
        "    property int ioniqStarAge: 0\n"
        "    property bool ioniqStarToggle: false\n"
        "    property double ioniqBgTransitionTs: 0\n"
        /* Read active brand straight from disk so Home tiles update without restarting AppHomeScreen */
        "    function ioniqRefreshBrand() {\n"
        "        ioniqRefreshModel()\n"
        "        ioniqRefreshLang()\n"
        "        var xhr = new XMLHttpRequest()\n"
        "        xhr.onreadystatechange = function() {\n"
        "            if (xhr.readyState !== XMLHttpRequest.DONE) return\n"
        "            var b = (\"\" + xhr.responseText).replace(/\\s+/g, \"\").toLowerCase()\n"
        "            if (b === \"kia\" || b === \"kia_blue\" || b === \"genesis\" || b === \"hyundai\") ioniqHomeBrand = b\n"
        "        }\n"
        "        try { xhr.open(\"GET\", \"file:///rw_data/ioniqapp/brand\", true); xhr.send(null) } catch (e) {}\n"
        "    }\n"
        /* Boot & live vehicle language sync: prefers TranslationsModel.STR_HOME_SETUP (immune to AppLauncher LANG=ko_KR.UTF-8) */
        "    property bool ioniqLangSynced: false\n"
        "    property bool ioniqLangSyncBusy: false\n"
        "    property bool ioniqLangAgain: false\n"
        "    function ioniqDetectCarLang() {\n"
        "        var tSetup = \"\"\n"
        "        if (typeof TranslationsModel !== \"undefined\" && TranslationsModel) {\n"
        "            if (TranslationsModel.STR_HOME_SETUP) tSetup += \" \" + TranslationsModel.STR_HOME_SETUP\n"
        "            if (typeof TranslationsModel.getDefineLocalize === \"function\") {\n"
        "                try { tSetup += \" \" + TranslationsModel.getDefineLocalize(\"STR_HOME_SETUP\") } catch (e) {}\n"
        "            }\n"
        "        }\n"
        "        tSetup = tSetup.toLowerCase()\n"
        "        if (/inställningar/.test(tSetup)) return \"sv\"\n"
        "        if (/indstillinger/.test(tSetup)) return \"da\"\n"
        "        if (/einstellungen/.test(tSetup)) return \"de\"\n"
        "        if (/paramètres/.test(tSetup)) return \"fr\"\n"
        "        if (/impostazioni/.test(tSetup)) return \"it\"\n"
        "        if (/ustawienia/.test(tSetup)) return \"pl\"\n"
        "        if (/nastavenia/.test(tSetup)) return \"sk\"\n"
        "        if (/ayarlar/.test(tSetup)) return \"tr\"\n"
        "        if (/ajustes|configuración/.test(tSetup)) return \"es\"\n"
        "        if (/設定/.test(tSetup)) return \"zh\"\n"
        "        if (/settings/.test(tSetup)) return \"en\"\n"
        "        if (typeof AppHomeModel !== \"undefined\" && typeof AppHomeModel.language === \"string\") {\n"
        "            var hl = AppHomeModel.language.replace(/^\\s+|\\s+$/g, \"\")\n"
        "            if (/^[a-zA-Z]{2}/.test(hl)) return hl.toLowerCase()\n"
        "        }\n"
        "        var loc = (typeof Qt !== \"undefined\" && Qt.locale) ? (\"\" + Qt.locale().name).toLowerCase() : \"\"\n"
        "        var lp = loc.slice(0, 2)\n"
        "        if (/^[a-z]{2}$/.test(lp) && lp !== \"en\" && lp !== \"ko\") return lp\n"
        "        var blob = \"\"\n"
        "        for (var p = 0; p < 2; p++) {\n"
        "            var m = null\n"
        "            try { m = getPageDisplayListModel(p) } catch (e) {}\n"
        "            if (!m) continue\n"
        "            var cnt = (typeof m.count === \"number\") ? m.count : ((typeof m.length === \"number\") ? m.length : 0)\n"
        "            for (var i = 0; i < cnt; i++) {\n"
        "                var it = (typeof m.get === \"function\") ? m.get(i) : m[i]\n"
        "                if (!it) continue\n"
        "                if (it.name) blob += \" \" + (\"\" + it.name).toLowerCase()\n"
        "                if (it.title) blob += \" \" + (\"\" + it.title).toLowerCase()\n"
        "                if (it.text) blob += \" \" + (\"\" + it.text).toLowerCase()\n"
        "                if (it.label) blob += \" \" + (\"\" + it.label).toLowerCase()\n"
        "            }\n"
        "        }\n"
        "        if (/inställningar/.test(blob)) return \"sv\"\n"
        "        if (/indstillinger/.test(blob)) return \"da\"\n"
        "        if (/einstellungen/.test(blob)) return \"de\"\n"
        "        if (/paramètres/.test(blob)) return \"fr\"\n"
        "        if (/impostazioni/.test(blob)) return \"it\"\n"
        "        if (/ustawienia/.test(blob)) return \"pl\"\n"
        "        if (/nastavenia/.test(blob)) return \"sk\"\n"
        "        if (/ayarlar/.test(blob)) return \"tr\"\n"
        "        if (/ajustes|configuración/.test(blob)) return \"es\"\n"
        "        if (/設定/.test(blob)) return \"zh\"\n"
        "        if (/settings/.test(blob)) return \"en\"\n"
        "        if (lp === \"en\") return \"en\"\n"
        "        return \"\"\n"
        "    }\n"
        "    function ioniqSyncCarLangOnce() {\n"
        "        if (ioniqLangSynced || ioniqLangSyncBusy) return\n"
        "        ioniqLangAgain = false\n"
        "        var det = ioniqDetectCarLang()\n"
        "        if (!det.length) return\n"
        "        ioniqLangSyncBusy = true\n"
        "        var xhr = new XMLHttpRequest()\n"
        "        xhr.onreadystatechange = function() {\n"
        "            if (xhr.readyState !== XMLHttpRequest.DONE) return\n"
        "            ioniqLangSyncBusy = false\n"
        "            if (xhr.status === 200) { ioniqLangSynced = true; ioniqRefreshLang() }\n"
        "            if (ioniqLangAgain) { ioniqLangSynced = false; ioniqSyncCarLangOnce() }    // the car changed its texts meanwhile\n"
        "        }\n"
        "        try {\n"
        "            xhr.open(\"POST\", \"http://127.0.0.1:8787/api/settings/syslang\", true)\n"
        "            xhr.setRequestHeader(\"Content-Type\", \"application/x-www-form-urlencoded\")\n"
        "            xhr.send(\"extra=\" + encodeURIComponent(det))\n"
        "        } catch (e) { ioniqLangSyncBusy = false }\n"
        "    }\n"
        /* Re-read brand and re-check Star-key armed state once when Control closes */
        "    onIoniqControlOpenChanged: { if (!ioniqControlOpen) { ioniqRefreshBrand(); ioniqStarArmed = true; if (!ioniqStarToggle) ioniqPageClosed() } }\n"
        "    onIoniqTerminalOpenChanged: { if (!ioniqControlOpen && !ioniqTerminalOpen) ioniqPageClosed() }\n"
        "    // Nobody asks for the key while one of our pages is open. What was pressed there is over when the driver closes it.\n"
        "    function ioniqPageClosed() {\n"
        "        if (!(typeof AppHomeModel !== \"undefined\" && AppHomeModel.isAtOtherApp)) ioniqStarOld = true\n"
        "    }\n"
        "    function ioniqCountEmptySlots(p) {\n"
        "        var m = getPageDisplayListModel(p);\n"
        "        if (!m) return 0;\n"
        "        var cnt = 0;\n"
        "        if (typeof m.count === \"number\") cnt = m.count;\n"
        "        else if (typeof m.length === \"number\") cnt = m.length;\n"
        "        var empty = 0;\n"
        "        for (var i = 0; i < cnt; i++) {\n"
        "            var it = (typeof m.get === \"function\") ? m.get(i) : m[i];\n"
        "            if (!(it && it.visible === true)) empty += 1;\n"
        "        }\n"
        "        return empty;\n"
        "    }\n",
        1,
        "QHMI_HomeScreenMain_Advanced.QRootScreen"
    );
    src = replace_exact(
        src,
        "                    pageIndex: allMenuIndex\n",
        "                    pageIndex: allMenuIndex\n"
        "                    enableIoniqControlTile: (allMenuIndex === totalPagesNormalMode - 1)\n"
        "                    ioniqBrand: ioniqHomeBrand\n"
        "                    ioniqModel: ioniqHomeModel\n"
        "                    ioniqLang: ioniqHomeLang\n",
        3,
        "QHMI_HomeScreenMain_Advanced.pageIndex"
    );
    src = replace_exact(
        src,
        "                    onItemClicked: {\n"
        "                        QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)\n"
        "                    }\n",
        "                    onItemClicked: {\n"
        "                        if (_itemID === 99001) {\n"
        "                            ioniqTerminalOpen = false\n"
        "                            ioniqControlOpen = true\n"
        "                        } else if (_itemID === 99002) {\n"
        "                            ioniqControlOpen = false\n"
        "                            ioniqTerminalOpen = true\n"
        "                        } else {\n"
        "                            QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)\n"
        "                            ioniqWait.tapped(_itemID)\n"
        "                        }\n"
        "                    }\n",
        3,
        "QHMI_HomeScreenMain_Advanced.onItemClicked"
    );
    src = replace_exact(
        src,
        "        // Checking condition to prevent reload list.\n",
        "        if (index >= 1 && index < 3 && ioniqCountEmptySlots(index - 1) < 2 && ioniqCountEmptySlots(index) >= 2)\n"
        "        {\n"
        "            index = index + 1\n"
        "        }\n"
        "        // Checking condition to prevent reload list.\n",
        1,
        "QHMI_HomeScreenMain_Advanced.updateDisplayList"
    );
    src = replace_exact(
        src,
        "        onMenuListUpdated: {\n",
        "        onMenuListUpdated: {\n"
        "            ioniqBgTransitionTs = Date.now()\n",
        1,
        "QHMI_HomeScreenMain_Advanced.onMenuListUpdated"
    );
    src = replace_exact(
        src,
        "        onRequestUpdatePageIndexChanged: {\n",
        "        onRequestUpdatePageIndexChanged: {\n"
        "            if (Date.now() - ioniqBgTransitionTs > 2500 && !(typeof AppHomeModel !== \"undefined\" && AppHomeModel.isAtOtherApp)) {\n"
        "                ioniqControlOpen = false\n"
        "                ioniqTerminalOpen = false\n"
        "            }\n",
        1,
        "QHMI_HomeScreenMain_Advanced.onRequestUpdatePageIndexChanged"
    );
    if (!src) return NULL;

    char loader_block[16384];
    int n = snprintf(
        loader_block, sizeof(loader_block),
        "\n"
        "    Loader {\n"
        "        id: ioniqControlLoader\n"
        "        anchors.fill: parent\n"
        "        z: 9999\n"
        "        active: ioniqControlOpen\n"
        "        visible: ioniqControlOpen\n"
        "        source: ioniqControlOpen ? \"%s/IoniqControlApp.qml\" : \"\"\n"
        "        onLoaded: { if (item && typeof item.initialBrand !== \"undefined\") item.initialBrand = ioniqHomeBrand }\n"
        "    }\n"
        "\n"
        "    Connections {\n"
        "        target: ioniqControlLoader.item\n"
        "        ignoreUnknownSignals: true\n"
        "        onCloseRequested: ioniqControlOpen = false\n"
        "    }\n"
        "\n"
        "    Loader {\n"
        "        id: ioniqTerminalLoader\n"
        "        anchors.fill: parent\n"
        "        z: 9999\n"
        "        active: ioniqTerminalOpen\n"
        "        visible: ioniqTerminalOpen\n"
        "        source: ioniqTerminalOpen ? \"%s/IoniqTerminalApp.qml\" : \"\"\n"
        "        onLoaded: { if (item && typeof item.initialBrand !== \"undefined\") item.initialBrand = ioniqHomeBrand }\n"
        "    }\n"
        "\n"
        "    Connections {\n"
        "        target: typeof AppHomeModel !== \"undefined\" ? AppHomeModel : null\n"
        "        ignoreUnknownSignals: true\n"
        "        onIsAtOtherAppChanged: {\n"
        "            ioniqBgTransitionTs = Date.now()\n"
        "            if (AppHomeModel.isAtOtherApp) {\n"
        "                ioniqControlOpen = false\n"
        "                ioniqTerminalOpen = false\n"
        "            } else {\n"
        "                ioniqStarArmed = true\n"
        "            }\n"
        "        }\n"
        "        onLanguageChanged: { ioniqLangSynced = false; ioniqLangAgain = true; ioniqSyncCarLangOnce() }\n"
        "        onTextUpdateChanged: { ioniqLangSynced = false; ioniqLangAgain = true; ioniqSyncCarLangOnce() }\n"
        "    }\n"
        "\n"
        "    Connections {\n"
        "        target: ioniqTerminalLoader.item\n"
        "        ignoreUnknownSignals: true\n"
        "        onCloseRequested: ioniqTerminalOpen = false\n"
        "    }\n"
        "\n"
        "    function ioniqCheckStarKey() {\n"
        "        if (ioniqStarXhr) {    // one at a time: with a backend that hangs they would pile up; given up after 4.5 s\n"
        "            ioniqStarAge = ioniqStarAge + 1\n"
        "            if (ioniqStarAge < 7) return\n"
        "            var gone = ioniqStarXhr\n"
        "            ioniqStarXhr = null\n"
        "            try { gone.abort() } catch (e) {}\n"
        "        }\n"
        "        ioniqStarAge = 0\n"
        "        var xhr = new XMLHttpRequest()\n"
        "        ioniqStarXhr = xhr\n"
        "        xhr.open(\"GET\", \"http://127.0.0.1:8787/api/starkey/poll\", true)\n"
        "        xhr.onreadystatechange = function() {\n"
        "            if (xhr.readyState !== XMLHttpRequest.DONE || ioniqStarXhr !== xhr) return\n"
        "            ioniqStarXhr = null\n"
        "            if (xhr.status !== 200) return\n"
        "            try {\n"
        "                var d = JSON.parse(xhr.responseText)\n"
        "                if (!d || !d.ok) return\n"
        "                if (d.brand === \"kia\" || d.brand === \"kia_blue\" || d.brand === \"genesis\" || d.brand === \"hyundai\") ioniqHomeBrand = d.brand\n"
        "                if (typeof d.lang === \"string\" && /^[a-z]{2}$/.test(d.lang)) ioniqHomeLang = d.lang\n"
        "                ioniqStarToggle = d.toggle === true\n"
        "                if (d.armed === false) { ioniqStarArmed = false; return }\n"
        "                var cnt = parseInt(d.count, 10)\n"
        "                var ts = parseInt(d.ts, 10)\n"
        "                if (isNaN(cnt)) return\n"
        "                var nowS = Math.floor(Date.now() / 1000)\n"
        "                var old = ioniqStarOld || Math.abs(nowS - ts) > 10\n"
        "                ioniqStarOld = false\n"
        "                if (ioniqStarLastCount === -1) {\n"
        "                    ioniqStarLastCount = cnt\n"
        "                    if (cnt > 0 && ts > 0 && Math.abs(nowS - ts) <= 4) {\n"
        "                        ioniqTerminalOpen = false\n"
        "                        ioniqControlOpen = true\n"
        "                    }\n"
        "                } else if (cnt !== ioniqStarLastCount) {\n"
        "                    ioniqStarLastCount = cnt\n"
        "                    if (cnt > 0 && !old) {\n"
        "                        ioniqTerminalOpen = false\n"
        "                        ioniqControlOpen = !(ioniqStarToggle && ioniqControlOpen)\n"
        "                    }\n"
        "                }\n"
        "            } catch (e) {}\n"
        "        }\n"
        "        try { xhr.send(null) } catch (e) { ioniqStarXhr = null }\n"
        "    }\n"
        "\n"
        "    Timer {\n"
        "        id: ioniqStarTimer\n"
        "        interval: 650\n"
        "        repeat: true\n"
        "        triggeredOnStart: true\n"
        "        running: ioniqStarArmed && (ioniqStarToggle || !ioniqControlOpen) && !ioniqTerminalOpen && !(typeof AppHomeModel !== \"undefined\" && AppHomeModel.isAtOtherApp)\n"
        "        onTriggered: { if (!ioniqLangSynced) ioniqSyncCarLangOnce(); ioniqCheckStarKey() }\n"
        "        Component.onCompleted: { ioniqRefreshBrand(); ioniqSyncCarLangOnce() }\n"
        "    }\n"
        "\n"
        "    Canvas {\n"
        "        id: ioniqHomeDrawn; width: 2; height: 2; contextType: \"2d\"\n"
        "        property int n: 0\n"
        "        property int tries: 0\n"
        "        property bool heard: false\n"
        "        function tell(k) {\n"
        "            var xhr = new XMLHttpRequest()\n"
        "            xhr.onreadystatechange = function() {\n"
        "                if (xhr.readyState === XMLHttpRequest.DONE && k === 3 && (\"\" + xhr.responseText).indexOf(\"ok\") >= 0) ioniqHomeDrawn.heard = true\n"
        "            }\n"
        "            try { xhr.open(\"GET\", \"http://127.0.0.1:8787/api/homeup?n=\" + k, true); xhr.send(null) } catch (e) {}\n"
        "        }\n"
        "        onPaint: { if (context) context.clearRect(0, 0, 2, 2) }\n"
        "        onPainted: { if (n >= 3) return; n = n + 1; tell(n); if (n < 3) requestPaint() }\n"
        "        Timer {\n"
        "            interval: 1500; repeat: true\n"
        "            running: ioniqHomeDrawn.n >= 3 && !ioniqHomeDrawn.heard && ioniqHomeDrawn.tries < 20\n"
        "            onTriggered: { ioniqHomeDrawn.tries = ioniqHomeDrawn.tries + 1; ioniqHomeDrawn.tell(3) }\n"
        "        }\n"
        "    }\n"
        "\n"
        "    Loader {\n"
        "        id: ioniqWait\n"
        "        anchors.fill: parent\n"
        "        z: 9998\n"
        "        source: \"%s/IoniqOpening.qml\"\n"
        "        function tapped(id) { if (item) item.tapped(id) }\n"
        "    }\n"
        "\n"
        "    Binding {\n"
        "        target: ioniqWait.item\n"
        "        property: \"homeGone\"\n"
        "        value: ioniqControlOpen || ioniqTerminalOpen || (typeof AppHomeModel !== \"undefined\" && !!AppHomeModel.isAtOtherApp)\n"
        "    }\n"
        "}\n",
        ui_base, ui_base, ui_base
    );
    if (n <= 0 || n >= (int)sizeof(loader_block)) { free(src); return NULL; }

    return replace_last_brace(src, loader_block, 0, "QHMI_HomeScreenMain_Advanced.qml");
}

/* ---- 3. Screen_AppStandbyClock_Confirm_Profile.qml (fastconfirm v12) ------- */
static char *patch_confirm_profile(char *src) {
    if (!src) return NULL;
    const char *req[3] = {
        "    id: root\n    visible: true\n",
        "id: idStandbyBackground",
        "id: txtDriveSafely"
    };
    for (int i = 0; i < 3; i++) {
        if (count_substr(src, req[i]) < 1) {
            fprintf(stderr, "ERROR: Confirm_Profile anchor missing: '%s'\n", req[i]);
            free(src);
            return NULL;
        }
    }

    static const char *fc_v12_block =
        "    id: root\n"
        "    visible: true\n"
        "    // MOD ioniqFastConfirmV12: hides both preloaded (isComingAppID 0) and active (isComingAppID 10)\n"
        "    // frames under idStandbyBackground (z=1000, root.enabled=false), draws a zero-animation 5%-stepped\n"
        "    // boot progress bar fed from /tmp/om_bootstat, waits for Home's 3rd paint (home3) before pressing\n"
        "    // Confirm (bounded fail-safe), and reveals stock UI on manual profile change, call, popup, or timeout.\n"
        "    property bool omAgree: AppStandbyClockModel.isComingAppID === 10\n"
        "    property bool omEarly: AppStandbyClockModel.isComingAppID === 0\n"
        "    property bool omFront: AppStandbyClockModel.appIDFromAppMainFront === 10\n"
        "    property bool omHide: (omAgree || omEarly) && !omShow\n"
        "    property int omPresses: 0\n"
        "    property int omTicks: 0\n"
        "    property int omWait: 0\n"
        "    property int omHomeWait: 0\n"
        "    property bool omGone: false\n"
        "    property bool omShow: false\n"
        "    property string omSaid: \"\"\n"
        "    onOmAgreeChanged: { if (omAgree) omLoad.ask() }\n"
        "    onOmFrontChanged: { if (omFront && omGone) omShow = true }\n"
        "    Binding { target: idStandbyBackground; property: \"z\"; value: root.omHide ? 1000 : 0 }\n"
        "    enabled: !omHide\n"
        "    Item {\n"
        "        id: omLoad; z: 1001; visible: root.omHide\n"
        "        x: 0; y: 90; width: idStandbyBackground.width; height: idStandbyBackground.height - 90\n"
        "        property string up: \"\"\n"
        "        property int pct: 0\n"
        "        property int ticks: 0\n"
        "        property bool asked: false\n"
        "        property bool homeReady: up.indexOf(\" home3 \") >= 0\n"
        "        property real part: (root.omAgree && (homeReady || !asked || up.length === 0)) ? 1.0 : Math.floor((pct > 0 ? pct : Math.min(90, 28 + ticks * 2.5)) / 5) * 0.05\n"
        "        function ask() {\n"
        "            var x = new XMLHttpRequest()\n"
        "            x.onreadystatechange = function() {\n"
        "                if (x.readyState !== XMLHttpRequest.DONE) return\n"
        "                omLoad.asked = true\n"
        "                var m = /pct=([0-9]+) up=(.*)/.exec(x.responseText)\n"
        "                if (m) { omLoad.pct = parseInt(m[1], 10); omLoad.up = m[2] }\n"
        "            }\n"
        "            try { x.open(\"GET\", \"file:///tmp/om_bootstat\"); x.send() } catch (e) {}\n"
        "        }\n"
        "        Timer { interval: 1000; repeat: true; running: omLoad.visible && (root.omEarly || (root.omAgree && root.omPresses === 0 && !omLoad.homeReady)); onTriggered: { if (root.omEarly) omLoad.ticks = omLoad.ticks + 1; omLoad.ask() } }\n"
        "        Component.onCompleted: ask()\n"
        "        Row {\n"
        "            anchors.horizontalCenter: parent.horizontalCenter; y: 240; spacing: 64\n"
        "            Repeater {\n"
        "                model: [[\"Home\", \"home\"], [\"Media\", \"media\"], [\"Radio\", \"radio\"], [\"Bluetooth\", \"bt\"], [\"Settings\", \"setup\"], [\"Navigation\", \"-\"]]\n"
        "                Text {\n"
        "                    property bool lit: (root.omAgree && (modelData[1] !== \"-\" || (omLoad.asked && omLoad.up.indexOf(\" nonav \") < 0))) || omLoad.up.indexOf(\" \" + modelData[1] + \" \") >= 0\n"
        "                    text: modelData[0]; font.pixelSize: 34; font.family: txtDriveSafely.font.family; color: txtDriveSafely.color\n"
        "                    opacity: lit ? 1.0 : 0.28\n"
        "                }\n"
        "            }\n"
        "        }\n"
        "        Rectangle { id: omTrack; anchors.horizontalCenter: parent.horizontalCenter; y: 325; width: 900; height: 6; radius: 3; color: txtDriveSafely.color; opacity: 0.18 }\n"
        "        Rectangle {\n"
        "            x: omTrack.x; y: omTrack.y; height: 6; radius: 3; color: txtDriveSafely.color\n"
        "            width: omTrack.width * omLoad.part\n"
        "        }\n"
        "        Text {\n"
        "            anchors.horizontalCenter: parent.horizontalCenter; y: 353\n"
        "            text: (root.omAgree && (omLoad.homeReady || !omLoad.asked || omLoad.up.length === 0)) ? \"Ready\" : \"Starting up\"; font.pixelSize: 28; font.family: txtDriveSafely.font.family; color: txtDriveSafely.color; opacity: 0.6\n"
        "        }\n"
        "    }\n"
        "    Timer {\n"
        "        interval: 5000; repeat: true; running: root.omEarly && !root.omShow\n"
        "        onTriggered: {\n"
        "            root.omWait = root.omWait + 1\n"
        "            if (root.omWait === 1) console.log(\"[3] [IONIQAPP] fastconfirm v12 hidden before agree request\")\n"
        "            if (root.omWait >= 24) { console.log(\"[3] [IONIQAPP] fastconfirm no agree request in 2 min - shown\"); root.omShow = true }\n"
        "        }\n"
        "    }\n"
        "    Timer {\n"
        "        interval: 600; repeat: true; running: root.omAgree && !root.omShow && !root.omGone\n"
        "        onTriggered: {\n"
        "            root.omTicks = root.omTicks + 1\n"
        "            if (AppStandbyClockModel.isCalling || AppStandbyClockModel.isSysPopupOn || AppStandbyClockModel.currentPopupID > 0) {\n"
        "                console.log(\"[3] [IONIQAPP] fastconfirm call/popup active - shown\")\n"
        "                root.omShow = true\n"
        "                return\n"
        "            }\n"
        "            var s = \"front \" + AppStandbyClockModel.appIDFromAppMainFront + \", btn \" + AppStandbyClockModel.enableBtn + \", drv \" + root.isDriving + \", call \" + root.isCalling\n"
        "            if (s !== root.omSaid) { root.omSaid = s; console.log(\"[3] [IONIQAPP] fastconfirm sees \" + s + \" (tick \" + root.omTicks + \", presses \" + root.omPresses + \")\") }\n"
        "            if (root.omPresses > 0) {\n"
        "                if (!root.omFront) { console.log(\"[3] [IONIQAPP] fastconfirm taken, front app \" + AppStandbyClockModel.appIDFromAppMainFront); root.omGone = true; root.isPressedConfirm = false }\n"
        "                else if (root.omTicks >= 17) { console.log(\"[3] [IONIQAPP] fastconfirm not taken in 10s - shown\"); root.omShow = true }\n"
        "                return\n"
        "            }\n"
        "            if (!root.omFront || !AppStandbyClockModel.enableBtn) {\n"
        "                if (root.omTicks >= 20) { console.log(\"[3] [IONIQAPP] fastconfirm not ready in 12s (\" + s + \") - shown\"); root.omShow = true }\n"
        "                return\n"
        "            }\n"
        "            var mp = AppStandbyClockModel.modelProfile\n"
        "            if (mp && mp.crtDriver !== -1 && mp.firstDriverID !== -1 && mp.crtDriver !== mp.firstDriverID) {\n"
        "                console.log(\"[3] [IONIQAPP] fastconfirm secondary driver profile - shown\")\n"
        "                root.omShow = true\n"
        "                return\n"
        "            }\n"
        "            if (!omLoad.homeReady) {\n"
        "                if (omLoad.asked && omLoad.up.length > 0) {\n"
        "                    if (root.omHomeWait < 30) {\n"
        "                        root.omHomeWait = root.omHomeWait + 1\n"
        "                        root.omTicks = 0\n"
        "                        if (root.omHomeWait === 1) console.log(\"[3] [IONIQAPP] fastconfirm waiting for Home 3rd paint\")\n"
        "                        return\n"
        "                    }\n"
        "                    console.log(\"[3] [IONIQAPP] fastconfirm Home paint wait cap (18s) - pressing\")\n"
        "                } else if (root.omHomeWait < 3) {\n"
        "                    root.omHomeWait = root.omHomeWait + 1\n"
        "                    omLoad.ask()\n"
        "                    return\n"
        "                }\n"
        "            }\n"
        "            root.omPresses = 1; root.omTicks = 0\n"
        "            console.log(\"[3] [IONIQAPP] fastconfirm single press 1\")\n"
        "            root.isPressedConfirm = true\n"
        "            QML_Handler.qmlSendEvtKey(HMIEVENTS.KEY_EVT_CONFIRMSCREEN_BUTTON_CONFIRM_CLICKED)\n"
        "        }\n"
        "    }\n"
        "    Connections {\n"
        "        target: AppStandbyClockModel\n"
        "        onAccStatusChanged: {\n"
        "            if (!AppStandbyClockModel.accStatus) {\n"
        "                root.omPresses = 0; root.omTicks = 0; root.omWait = 0; root.omHomeWait = 0; root.omGone = false; root.omShow = false; root.isPressedConfirm = false\n"
        "            }\n"
        "        }\n"
        "        onIsPowerOffChanged: {\n"
        "            if (AppStandbyClockModel.isPowerOff) {\n"
        "                root.omPresses = 0; root.omTicks = 0; root.omWait = 0; root.omHomeWait = 0; root.omGone = false; root.omShow = false; root.isPressedConfirm = false\n"
        "            }\n"
        "        }\n"
        "    }\n";

    return replace_exact(
        src,
        "    id: root\n    visible: true\n",
        fc_v12_block,
        1,
        "Confirm_Profile.root_visible"
    );
}

/* ---- 4. Screen_AppStandbyClock_Confirm.qml --------------------------------- */
static char *patch_confirm_simple(char *src) {
    src = replace_exact(
        src,
        "    property bool isWideScreen: AppStandbyClockModel.wideScreen\n",
        "    property bool isWideScreen: AppStandbyClockModel.wideScreen\n"
        "    property bool ioniqAutoConfirmSent: false\n"
        "    property bool ioniqShowFallbackUi: false\n"
        "    property bool ioniqArmed: true\n",
        1,
        "Confirm_Simple.isWideScreen"
    );
    src = replace_exact(
        src,
        "    Item {\n        id: bg\n",
        "    Item {\n        id: bg\n        opacity: root.ioniqShowFallbackUi ? 1.0 : 0.0\n",
        1,
        "Confirm_Simple.bg"
    );
    src = replace_exact(
        src,
        "    Item {\n        id: group1\n",
        "    Item {\n        id: group1\n        opacity: root.ioniqShowFallbackUi ? 1.0 : 0.0\n",
        1,
        "Confirm_Simple.group1"
    );
    src = replace_exact(
        src,
        "    Item {\n        id:     group2\n",
        "    Item {\n        id:     group2\n        opacity: root.ioniqShowFallbackUi ? 1.0 : 0.0\n",
        1,
        "Confirm_Simple.group2"
    );

    static const char *auto_block =
        "\n"
        "    function ioniqTryAutoConfirm(isRetry) {\n"
        "        if (!ioniqArmed) {\n"
        "            ioniqShowFallbackUi = true;\n"
        "            return;\n"
        "        }\n"
        "        if (AppStandbyClockModel.isCalling || AppStandbyClockModel.isSysPopupOn || AppStandbyClockModel.currentPopupID > 0) {\n"
        "            ioniqShowFallbackUi = true;\n"
        "            ioniqAutoConfirmSent = true;\n"
        "            ioniqArmed = false;\n"
        "            ioniqAutoConfirmPoll.stop();\n"
        "            ioniqAutoConfirmFallback.stop();\n"
        "            return;\n"
        "        }\n"
        "        if (!AppStandbyClockModel.enableBtn) return;\n"
        "        if (ioniqAutoConfirmSent && !isRetry) return;\n"
        "        ioniqAutoConfirmSent = true;\n"
        "        console.log(\"[3] [IONIQAPP] auto-confirm simple disclaimer (retry=\" + (isRetry ? 1 : 0) + \")\");\n"
        "        QML_Handler.qmlSendEvtKey(HMIEVENTS.KEY_EVT_CONFIRMSCREEN_BUTTON_CONFIRM_CLICKED);\n"
        "    }\n"
        "\n"
        "    Timer {\n"
        "        id: ioniqAutoConfirmPoll\n"
        "        interval: 150\n"
        "        repeat: true\n"
        "        running: true\n"
        "        property int ticks: 0\n"
        "        onTriggered: {\n"
        "            ticks += 1;\n"
        "            if (!ioniqArmed) {\n"
        "                stop();\n"
        "                ioniqAutoConfirmFallback.stop();\n"
        "                ioniqShowFallbackUi = true;\n"
        "                return;\n"
        "            }\n"
        "            if (AppStandbyClockModel.appIDFromAppMainFront > 0 &&\n"
        "                AppStandbyClockModel.appIDFromAppMainFront !== 10) {\n"
        "                stop();\n"
        "                ioniqAutoConfirmFallback.stop();\n"
        "                ioniqShowFallbackUi = true;\n"
        "                ioniqArmed = false;\n"
        "                return;\n"
        "            }\n"
        "            if (AppStandbyClockModel.isCalling || AppStandbyClockModel.isSysPopupOn || AppStandbyClockModel.currentPopupID > 0) {\n"
        "                stop();\n"
        "                ioniqAutoConfirmFallback.stop();\n"
        "                ioniqShowFallbackUi = true;\n"
        "                ioniqAutoConfirmSent = true;\n"
        "                ioniqArmed = false;\n"
        "                return;\n"
        "            }\n"
        "            if (ticks >= 5 && !ioniqAutoConfirmSent && AppStandbyClockModel.enableBtn) {\n"
        "                ioniqTryAutoConfirm(false);\n"
        "            } else if (ioniqAutoConfirmSent && (ticks === 10 || ticks === 16 || ticks === 22 || ticks === 30)) {\n"
        "                ioniqTryAutoConfirm(true);\n"
        "            }\n"
        "            if (ticks >= 34) {\n"
        "                stop();\n"
        "                ioniqShowFallbackUi = true;\n"
        "            }\n"
        "        }\n"
        "    }\n"
        "\n"
        "    Timer {\n"
        "        id: ioniqAutoConfirmFallback\n"
        "        interval: 5500\n"
        "        repeat: false\n"
        "        running: true\n"
        "        onTriggered: {\n"
        "            if (!ioniqShowFallbackUi) {\n"
        "                ioniqShowFallbackUi = true;\n"
        "            }\n"
        "        }\n"
        "    }\n"
        "\n"
        "    Connections {\n"
        "        target: AppStandbyClockModel\n"
        "        onEnableBtnChanged: {\n"
        "            if (ioniqArmed && AppStandbyClockModel.enableBtn && !ioniqAutoConfirmSent && ioniqAutoConfirmPoll.ticks >= 5) {\n"
        "                ioniqTryAutoConfirm(false);\n"
        "            }\n"
        "        }\n"
        "        onConfirmIsStartChanged: {\n"
        "            ioniqAutoConfirmPoll.stop();\n"
        "        }\n"
        "        onAccStatusChanged: {\n"
        "            if (!AppStandbyClockModel.accStatus) ioniqArmed = true;\n"
        "        }\n"
        "        onIsPowerOffChanged: {\n"
        "            if (AppStandbyClockModel.isPowerOff) ioniqArmed = true;\n"
        "        }\n"
        "        onAppIDFromAppMainFrontChanged: {\n"
        "            if (AppStandbyClockModel.appIDFromAppMainFront > 0 &&\n"
        "                AppStandbyClockModel.appIDFromAppMainFront !== 10) {\n"
        "                ioniqAutoConfirmPoll.stop();\n"
        "                ioniqAutoConfirmFallback.stop();\n"
        "                ioniqShowFallbackUi = true;\n"
        "                ioniqArmed = false;\n"
        "            } else if (AppStandbyClockModel.appIDFromAppMainFront === 10) {\n"
        "                if (ioniqArmed) {\n"
        "                    ioniqAutoConfirmSent = false;\n"
        "                    ioniqShowFallbackUi = false;\n"
        "                    ioniqAutoConfirmPoll.ticks = 0;\n"
        "                    ioniqAutoConfirmPoll.restart();\n"
        "                    ioniqAutoConfirmFallback.restart();\n"
        "                } else {\n"
        "                    ioniqShowFallbackUi = true;\n"
        "                    ioniqAutoConfirmSent = true;\n"
        "                }\n"
        "            }\n"
        "        }\n"
        "    }\n"
        "}\n";

    return replace_last_brace(src, auto_block, 0, "Screen_AppStandbyClock_Confirm.qml");
}

/* ---- 5. Statusbar/qml_{eco3.0,new2.0,genesis}/main.qml --------------------- */
/* with_precond = 0 leaves out the battery pre-conditioning button (cars that are not electric) */
static char *patch_statusbar(char *src, const char *ui_base, int with_precond) {
    if (!src) return NULL;
    const char *anchors[4] = {
        "id: rightList",
        "id:                     date",
        "id: voiceBTN",
        "leftMargin:         ST_DEVICE_WIDTH !== 1920 ? 788 : 1116"
    };
    for (int i = 0; i < 4; i++) {
        int c = count_substr(src, anchors[i]);
        if (c != 1) {
            fprintf(stderr, "ERROR: Statusbar anchor mismatch: '%s' found %dx (expected 1)\n",
                    anchors[i], c);
            free(src);
            return NULL;
        }
    }

    int is_eco3 = count_substr(src, "TextColorEco3DayNormal") > 0;
    int is_new2 = !is_eco3 && (count_substr(src, "TextColorNewDayNormal") > 0);

    static const char *host_guard =
        "\n"
        "    // MOD ioniqapp: AppNavi statically links OpenSSL 1.1.x while Qt5Network links libssl.so.1.0.2;\n"
        "    // any XMLHttpRequest inside AppNavi SIGSEGVs in SSL_CTX_new -> never instantiate XHR there.\n"
        "    property bool iqBarSafeHost: ((typeof ImageProviderID === \"undefined\") || ((\"\" + ImageProviderID).toLowerCase().indexOf(\"navi\") < 0)) && ((typeof Qt === \"undefined\") || !Qt.application || !Qt.application.name || ((\"\" + Qt.application.name).toLowerCase().indexOf(\"navi\") < 0))\n";

    static const char *btn_fmt =
        "\n"
        "    // MOD ioniqapp statusbar button: %s\n"
        "    Item {\n"
        "        id: iqBar%s\n"
        "        visible: iqBarSafeHost && ST_DEVICE_WIDTH === 1920\n"
        "        width: 84\n"
        "        height: SttBar_ConstantModel.STATUS_BAR_HEIGHT\n"
        "        x: %s\n"
        "        y: 0\n"
        "        z: 50\n"
        "        property bool busy: false\n"
        "\n"
        "        Image {\n"
        "            id: iqBar%sIcon\n"
        "            anchors.centerIn: parent\n"
        "            source: \"%s/%s\"\n"
        "            visible: false\n"
        "        }\n"
        "\n"
        "        ColorOverlay {\n"
        "            anchors.fill: iqBar%sIcon\n"
        "            source: iqBar%sIcon\n"
        "            opacity: iqBar%s.busy ? 0.45 : 1.0\n"
        "            color: %s\n"
        "        }\n"
        "\n"
        "        MouseArea {\n"
        "            id: iqBar%sArea\n"
        "            anchors.fill: parent\n"
        "            onClicked: {\n"
        "                if (!iqBarSafeHost || iqBar%s.busy) return\n"
        "                iqBar%s.busy = true\n"
        "                iqBar%sBusy.restart()\n"
        "                var xhr = new XMLHttpRequest()\n"
        "                try {\n"
        "                    xhr.open(\"POST\", \"http://127.0.0.1:8787%s\", true)\n"
        "                    xhr.setRequestHeader(\"Content-Type\", \"application/x-www-form-urlencoded\")\n"
        "                    xhr.send(\"%s\")\n"
        "                } catch (e) {}\n"
        "            }\n"
        "        }\n"
        "\n"
        "        Timer {\n"
        "            id: iqBar%sBusy\n"
        "            interval: 2500\n"
        "            repeat: false\n"
        "            onTriggered: iqBar%s.busy = false\n"
        "        }\n"
        "    }\n";

    char c1[512], c2[512];
    if (is_eco3) {
        snprintf(c1, sizeof(c1),
                 "iqBarPrecondArea.pressed ? (AppStatusbarModel.dayNightMode ? SttBar_ConstantModel.TextColorEco3DayPress : SttBar_ConstantModel.TextColorEco3NightPress) : (AppStatusbarModel.dayNightMode ? SttBar_ConstantModel.TextColorEco3DayNormal : SttBar_ConstantModel.TextColorEco3NightNormal)");
        snprintf(c2, sizeof(c2),
                 "iqBarCarplayArea.pressed ? (AppStatusbarModel.dayNightMode ? SttBar_ConstantModel.TextColorEco3DayPress : SttBar_ConstantModel.TextColorEco3NightPress) : (AppStatusbarModel.dayNightMode ? SttBar_ConstantModel.TextColorEco3DayNormal : SttBar_ConstantModel.TextColorEco3NightNormal)");
    } else if (is_new2) {
        /* Kia (getBuyer === 0) uses a dark status bar day & night; Hyundai new2.0 switches Day/Night */
        snprintf(c1, sizeof(c1),
                 "AppStatusbarModel.getBuyer === 0 ? (iqBarPrecondArea.pressed ? SttBar_ConstantModel.TextColorNewGui4ThPress : SttBar_ConstantModel.TextColorNewNightNormal) : (AppStatusbarModel.dayNightMode ? (iqBarPrecondArea.pressed ? SttBar_ConstantModel.TextColorNewGui4ThPress : SttBar_ConstantModel.TextColorNewDayNormal) : (iqBarPrecondArea.pressed ? SttBar_ConstantModel.TextColorNewGui4ThPress : SttBar_ConstantModel.TextColorNewNightNormal))");
        snprintf(c2, sizeof(c2),
                 "AppStatusbarModel.getBuyer === 0 ? (iqBarCarplayArea.pressed ? SttBar_ConstantModel.TextColorNewGui4ThPress : SttBar_ConstantModel.TextColorNewNightNormal) : (AppStatusbarModel.dayNightMode ? (iqBarCarplayArea.pressed ? SttBar_ConstantModel.TextColorNewGui4ThPress : SttBar_ConstantModel.TextColorNewDayNormal) : (iqBarCarplayArea.pressed ? SttBar_ConstantModel.TextColorNewGui4ThPress : SttBar_ConstantModel.TextColorNewNightNormal))");
    } else {
        snprintf(c1, sizeof(c1), "SttBar_ConstantModel.TextColorGenesisNormal");
        snprintf(c2, sizeof(c2), "SttBar_ConstantModel.TextColorGenesisNormal");
    }

    static const char opening[] =
        "\n"
        "    // MOD ioniqapp statusbar: the CarPlay button blinks while CarPlay is being opened, also over other apps\n"
        "    SequentialAnimation {\n"
        "        id: iqBarOpening\n"
        "        property int phase: 0\n"
        "        property bool on: phase > 0 && iqBarCarplay.visible\n"
        "        running: on\n"
        "        loops: Animation.Infinite\n"
        "        onOnChanged: if (!on) iqBarCarplay.opacity = 1\n"
        "        NumberAnimation { target: iqBarCarplay; property: \"opacity\"; to: 0.25; duration: 450 }\n"
        "        NumberAnimation { target: iqBarCarplay; property: \"opacity\"; to: 1; duration: 450 }\n"
        "    }\n"
        "    Timer {\n"
        "        id: iqBarOpeningTimer\n"
        "        interval: iqBarOpening.phase > 0 ? 1000 : 2000\n"
        "        repeat: true\n"
        "        property bool bridgeInstalled: true\n"
        "        running: iqBarSafeHost && iqBarCarplay.visible && bridgeInstalled\n"
        "        property var asked: null\n"
        "        property int age: 0\n"
        "        onTriggered: {\n"
        "            if (!iqBarSafeHost) return\n"
        "            if (asked) {    // one at a time, given up after 5 rounds\n"
        "                age = age + 1\n"
        "                if (age < 5) return\n"
        "                var old = asked\n"
        "                asked = null\n"
        "                iqBarOpening.phase = 0\n"
        "                try { old.abort() } catch (e) {}\n"
        "            }\n"
        "            age = 0\n"
        "            var xhr = new XMLHttpRequest()\n"
        "            asked = xhr\n"
        "            xhr.onreadystatechange = function() {\n"
        "                if (xhr.readyState !== XMLHttpRequest.DONE || iqBarOpeningTimer.asked !== xhr) return\n"
        "                iqBarOpeningTimer.asked = null\n"
        "                var p = 0\n"
        "                try {\n"
        "                    var d = JSON.parse(xhr.responseText)\n"
        "                    if (d && d.installed === false) {\n"
        "                        iqBarOpeningTimer.bridgeInstalled = false\n"
        "                        iqBarOpening.phase = 0\n"
        "                        return\n"
        "                    }\n"
        "                    p = (d && d.opening) ? d.opening : 0\n"
        "                } catch (e) {}\n"
        "                iqBarOpening.phase = p\n"
        "            }\n"
        "            try { xhr.open(\"GET\", \"http://127.0.0.1:8787/api/carplay/opening\", true); xhr.send(null) } catch (e) { asked = null; iqBarOpening.phase = 0 }\n"
        "        }\n"
        "    }\n";

    char b1[4096], b2[4096], both[12288];
    int n1 = snprintf(
        b1, sizeof(b1), btn_fmt,
        "Precond", "Precond",
        "Math.min(date.x + date.paintedWidth + 100 - width / 2, rightList.x - width - 8)",
        "Precond", ui_base, "bar_precond.png",
        "Precond", "Precond", "Precond", c1,
        "Precond", "Precond", "Precond", "Precond",
        "/api/precond/toggle", "extra=bar",
        "Precond", "Precond"
    );
    int n2 = snprintf(
        b2, sizeof(b2), btn_fmt,
        "Carplay", "Carplay",
        with_precond
            ? "voiceBTN.visible ? Math.min(iqBarPrecond.x + width, rightList.x - width - 8) : 660 - width / 2"
            : "voiceBTN.visible ? Math.min(date.x + date.paintedWidth + 100 - width / 2, rightList.x - width - 8) : 660 - width / 2",
        "Carplay", ui_base, "bar_carplay.png",
        "Carplay", "Carplay", "Carplay", c2,
        "Carplay", "Carplay", "Carplay", "Carplay",
        "/api/carplay/front", "",
        "Carplay", "Carplay"
    );
    if (n1 <= 0 || n1 >= (int)sizeof(b1) || n2 <= 0 || n2 >= (int)sizeof(b2)) {
        free(src);
        return NULL;
    }
    int nb = snprintf(both, sizeof(both), "%s%s%s%s", host_guard, with_precond ? b1 : "", b2, opening);
    if (nb <= 0 || nb >= (int)sizeof(both)) {
        free(src);
        return NULL;
    }
    return replace_last_brace(src, both, 1, "Statusbar/main.qml");
}

/* ---- 6. Split-Screen AssistantWindow & ElectricityUseWidget ---------------- */
static char *patch_ringlist(char *src, const char *label) {
    src = replace_exact(
        src,
        "            Loader {\n"
        "                id: load\n",
        "            // MOD ioniqapp: Split-Screen EV Dashboard visibility & theme hook (any slot)\n"
        "            Binding {\n"
        "                target: (load.item && load.item.omPanel) ? load.item : null; property: \"omShown\"\n"
        "                value: AWModel.parentVisible && delegateItem.y > -300 && delegateItem.y < 300\n"
        "            }\n"
        "            Binding {\n"
        "                target: (load.item && load.item.omPanel) ? load.item : null; property: \"omDay\"\n"
        "                value: AWModel.dayNightSuffix === \"#GUI_DAY\"\n"
        "            }\n"
        "            Loader {\n"
        "                id: load\n",
        1,
        label
    );
    src = replace_exact(
        src,
        "                    onClicked: {\n"
        "                        console.debug(\"[3] onClicked\")\n"
        "                        currentPluginCliched()\n"
        "                    }\n",
        "                    onClicked: {\n"
        "                        console.debug(\"[3] onClicked\")\n"
        "                        if(load.item && load.item.omPanel) return\n"
        "                        currentPluginCliched()\n"
        "                    }\n",
        1,
        label
    );
    src = replace_exact(
        src,
        "                        if(!myList.moving  && (delegateItem.y < 1)&&(delegateItem.y > -1)){\n"
        "                            currentPluginPosPressed(0, mouseX, mouseY, pluginID, pluginName)\n",
        "                        if(!myList.moving  && (delegateItem.y < 1)&&(delegateItem.y > -1) && !(load.item && load.item.omPanel)){\n"
        "                            currentPluginPosPressed(0, mouseX, mouseY, pluginID, pluginName)\n",
        1,
        label
    );
    src = replace_exact(
        src,
        "                        if(!myList.moving){\n"
        "                            currentPluginPosReleased(0, mouseX, mouseY, pluginID, pluginName)\n"
        "                            if((mouseX > 0) && (mouseY > 0)) {\n"
        "                                AWQML_Controller.qmlSendEvent(CARD_HMIEVENTS_AW.KEY_EVT_WIDGET_RELEASED)\n"
        "                            }\n"
        "                        }\n",
        "                        if(!myList.moving){\n"
        "                            if(load.item && load.item.omPanel) {\n"
        "                                if((mouseX > 0) && (mouseY > 0) && load.item.omTap) load.item.omTap(mouseX, mouseY)\n"
        "                            } else {\n"
        "                                currentPluginPosReleased(0, mouseX, mouseY, pluginID, pluginName)\n"
        "                                if((mouseX > 0) && (mouseY > 0)) {\n"
        "                                    AWQML_Controller.qmlSendEvent(CARD_HMIEVENTS_AW.KEY_EVT_WIDGET_RELEASED)\n"
        "                                }\n"
        "                            }\n"
        "                        }\n",
        1,
        label
    );
    src = replace_exact(
        src,
        "                        if(!myList.moving && AWModel.isPressButton){\n"
        "                            currentPluginPosChanged(0, mouseX, mouseY)\n"
        "                        }\n",
        "                        if(!myList.moving && AWModel.isPressButton && !(load.item && load.item.omPanel)){\n"
        "                            currentPluginPosChanged(0, mouseX, mouseY)\n"
        "                        }\n",
        1,
        label
    );
    src = replace_exact(
        src,
        "                            if(!myList.moving){\n"
        "                                currentPluginPosReleased(0, mouseX, mouseY, pluginID, pluginName)\n"
        "                            }\n",
        "                            if(!myList.moving && !(load.item && load.item.omPanel)){\n"
        "                                currentPluginPosReleased(0, mouseX, mouseY, pluginID, pluginName)\n"
        "                            }\n",
        1,
        label
    );
    return replace_exact(
        src,
        "                        if(!myList.moving){\n"
        "                            currentPluginPosChanged(0, 0, 0)\n"
        "                            currentPluginPosReleased(0, 0, 0, pluginID, pluginName)\n"
        "                        }\n",
        "                        if(!myList.moving && !(load.item && load.item.omPanel)){\n"
        "                            currentPluginPosChanged(0, 0, 0)\n"
        "                            currentPluginPosReleased(0, 0, 0, pluginID, pluginName)\n"
        "                        }\n",
        1,
        label
    );
}

static char *patch_ringlist4g(char *src, const char *label) {
    src = patch_ringlist(src, label);
    src = replace_exact(
        src,
        "                if(myList.currentIndex != AWModel.awListCurrentIndex && isAnimationStarted){\n"
        "                    AWModel.awListCurrentIndex = myList.currentIndex\n"
        "                }\n"
        "                isAnimationStarted = false\n",
        "                if(myList.currentIndex != AWModel.awListCurrentIndex && isAnimationStarted){\n"
        "                    AWModel.awListCurrentIndex = myList.currentIndex\n"
        "                }\n"
        "                if(isAnimationStarted) myList.omChosen()\n"
        "                isAnimationStarted = false\n"
        "                myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n",
        1,
        label
    );
    src = replace_exact(
        src,
        "        onModelChanged: {\n"
        "            if(myList.count <= 1 && interactive){\n"
        "                interactive = false\n"
        "            }\n"
        "\n"
        "        }\n",
        "        onModelChanged: {\n"
        "            if(myList.count <= 1 && interactive){\n"
        "                interactive = false\n"
        "            }\n"
        "            if(AWModel.isListReady && myList.count > 0){\n"
        "                var _omIdx = (AWModel.awListCurrentIndex >= 0 && AWModel.awListCurrentIndex < myList.count) ? AWModel.awListCurrentIndex : 0\n"
        "                myList.positionViewAtIndex(_omIdx, PathView.Center)\n"
        "                myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n"
        "            }\n"
        "        }\n"
        "\n"
        "        // MOD ioniqapp: the driver's card is remembered by name. The car hides and shows cards (Map, Media), so the\n"
        "        // same row can be another card a moment later. Without names (omCardAt gives \"\") nothing here acts.\n"
        "        property string omWanted: \"\"\n"
        "        property bool omRowsMoved: false\n"
        "        property bool omJumped: false\n"
        "        property int omTries: 0\n"
        "        function omCardAt(row) {\n"
        "            var it = (row >= 0 && row < omCards.count) ? omCards.itemAt(row) : null\n"
        "            return it ? it.card : \"\"\n"
        "        }\n"
        "        function omRowOf(card) {\n"
        "            if(omCardAt(AWModel.awListCurrentIndex) === card) return AWModel.awListCurrentIndex\n"
        "            for(var i = 0; i < omCards.count; i++) if(omCardAt(i) === card) return i\n"
        "            return -1\n"
        "        }\n"
        "        function omChosen() {\n"
        "            var card = omCardAt(myList.currentIndex)\n"
        "            if(card !== \"\") omWanted = card\n"
        "        }\n"
        "        function omRowsChanged() {\n"
        "            omRowsMoved = true\n"
        "            omJumped = false\n"
        "            omTries = 0\n"
        "            omFix.restart()\n"
        "            omQuiet.restart()\n"
        "        }\n"
        "        // Together with a change of the rows it only follows the rows. Alone it is the car's own wish and counts.\n"
        "        function omIndexMoved() {\n"
        "            if(omRowsMoved){\n"
        "                omFix.restart()\n"
        "            } else {\n"
        "                omJumped = true\n"
        "                omQuiet.restart()\n"
        "            }\n"
        "        }\n"
        "        function omRestore() {\n"
        "            if(omWanted === \"\" || myList.moving || !AWModel.isListReady || omTries >= 3) return\n"
        "            var row = omRowOf(omWanted)\n"
        "            if(row < 0 || row >= myList.count) return    // hidden now: it comes back together with its row\n"
        "            if(AWModel.awListCurrentIndex !== row){\n"
        "                omTries = omTries + 1\n"
        "                AWModel.awListCurrentIndex = row\n"
        "            }\n"
        "            myList.positionViewAtIndex(row, PathView.Center)\n"
        "            myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n"
        "        }\n"
        "        Item {\n"
        "            visible: false\n"
        "            Repeater {\n"
        "                id: omCards\n"
        "                model: String(myList.model).indexOf(\"DelegateModel\") >= 0 ? null : myList.model\n"
        "                delegate: Item { property string card: (typeof pluginName === \"string\") ? pluginName : \"\" }\n"
        "                onItemAdded: myList.omRowsChanged()\n"
        "                onItemRemoved: myList.omRowsChanged()\n"
        "            }\n"
        "        }\n"
        "        Timer {\n"
        "            id: omFix\n"
        "            interval: 1\n"
        "            onTriggered: myList.omRestore()\n"
        "        }\n"
        "        Timer {\n"
        "            id: omQuiet\n"
        "            interval: myList.omWanted === \"\" ? 2000 : 300    // after a start the cards arrive one by one\n"
        "            onTriggered: {\n"
        "                if(myList.moving) return    // again when the finger is gone\n"
        "                myList.omRowsMoved = false\n"
        "                if(!AWModel.isListReady || myList.count === 0) return\n"
        "                var card = myList.omCardAt(AWModel.awListCurrentIndex)\n"
        "                if(card !== \"\" && (myList.omWanted === \"\" || myList.omJumped)) myList.omWanted = card\n"
        "                myList.omJumped = false\n"
        "            }\n"
        "        }\n"
        "        Connections {\n"
        "            target: myList\n"
        "            onMovingChanged: {\n"
        "                if(!myList.moving && myList.omRowsMoved){\n"
        "                    omFix.restart()\n"
        "                    omQuiet.restart()\n"
        "                }\n"
        "            }\n"
        "        }\n",
        1,
        label
    );
    return replace_exact(
        src,
        "            onJumpDirectToIndex:\n"
        "            {\n"
        "                myList.positionViewAtIndex(AWModel.awListCurrentIndex, PathView.Center)\n"
        "                myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n"
        "            }\n",
        "            onJumpDirectToIndex:\n"
        "            {\n"
        "                myList.positionViewAtIndex(AWModel.awListCurrentIndex, PathView.Center)\n"
        "                myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n"
        "                myList.omIndexMoved()\n"
        "            }\n"
        "\n"
        "            onCurrentAWListIndexChanged:\n"
        "            {\n"
        "                myList.omIndexMoved()\n"
        "                if(!myList.moving && !myList.isAnimationStarted && AWModel.isListReady && myList.count > 0 && AWModel.awListCurrentIndex >= 0 && AWModel.awListCurrentIndex < myList.count){\n"
        "                    if(myList.currentIndex !== AWModel.awListCurrentIndex){\n"
        "                        myList.positionViewAtIndex(AWModel.awListCurrentIndex, PathView.Center)\n"
        "                    }\n"
        "                    myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n"
        "                }\n"
        "            }\n",
        1,
        label
    );
}

static char *patch_electricity_main_aw(char *src) {
    src = replace_exact(
        src,
        "        anchors.centerIn: parent\n",
        "        anchors.fill: parent\n",
        1,
        "ElectricityUseWidget/main_AW.centerIn"
    );
    return replace_exact(
        src,
        "    Loader {\n"
        "        id: idLoader\n",
        "    // MOD ioniqapp: forward visibility, theme & taps from QHMI_RingList to IoniqSplitPanel\n"
        "    property bool omPanel: true\n"
        "    property bool omShown: false\n"
        "    property bool omDay: true\n"
        "    function omTap(x, y) { if (idLoader.item && idLoader.item.omTap) idLoader.item.omTap(x, y) }\n"
        "    Binding { target: idLoader.item; property: \"shown\"; value: root.omShown }\n"
        "    Binding { target: idLoader.item; property: \"omDay\"; value: root.omDay }\n"
        "\n"
        "    Loader {\n"
        "        id: idLoader\n",
        1,
        "ElectricityUseWidget/main_AW.idLoader"
    );
}

static int run_split_mode(const char *aw_dir, const char *eu_dir, const char *out_dir) {
    char f_rl[1024], f_rl4[1024], f_maw[1024], f_saw[1024];
    snprintf(f_rl, sizeof(f_rl), "%s/QHMI_RingList.qml", aw_dir);
    snprintf(f_rl4, sizeof(f_rl4), "%s/QHMI_RingList4G.qml", aw_dir);
    snprintf(f_maw, sizeof(f_maw), "%s/main_AW.qml", eu_dir);
    snprintf(f_saw, sizeof(f_saw), "%s/QHMI_PHEVWidget_ScreenMain_AW.qml", eu_dir);

    size_t rl_len = 0, rl4_len = 0, maw_len = 0, saw_len = 0;
    char *rl_raw = read_entire_file(f_rl, &rl_len);
    char *rl4_raw = rl_raw ? read_entire_file(f_rl4, &rl4_len) : NULL;
    char *maw_raw = rl4_raw ? read_entire_file(f_maw, &maw_len) : NULL;
    char *saw_raw = maw_raw ? read_entire_file(f_saw, &saw_len) : NULL;
    if (!rl_raw || !rl4_raw || !maw_raw || !saw_raw) {
        free(rl_raw); free(rl4_raw); free(maw_raw); free(saw_raw);
        return 1;
    }

    char rl_sha[65], rl4_sha[65], maw_sha[65], saw_sha[65];
    sha256_bytes((const uint8_t *)rl_raw, rl_len, rl_sha);
    sha256_bytes((const uint8_t *)rl4_raw, rl4_len, rl4_sha);
    sha256_bytes((const uint8_t *)maw_raw, maw_len, maw_sha);
    sha256_bytes((const uint8_t *)saw_raw, saw_len, saw_sha);
    free(saw_raw);

    char *rl_patched = patch_ringlist(rl_raw, "QHMI_RingList.qml");
    if (!rl_patched) { free(rl4_raw); free(maw_raw); return 1; }
    char *rl4_patched = patch_ringlist4g(rl4_raw, "QHMI_RingList4G.qml");
    if (!rl4_patched) { free(rl_patched); free(maw_raw); return 1; }
    char *maw_patched = patch_electricity_main_aw(maw_raw);
    if (!maw_patched) { free(rl_patched); free(rl4_patched); return 1; }

    if (mkdir_p(out_dir) != 0) {
        fprintf(stderr, "ERROR: Cannot create output directory: %s\n", out_dir);
        free(rl_patched); free(rl4_patched); free(maw_patched);
        return 1;
    }

    char out_path[1024];
    snprintf(out_path, sizeof(out_path), "%s/QHMI_RingList.qml", out_dir);
    if (write_entire_file(out_path, rl_patched, strlen(rl_patched)) != 0) goto sfail;

    snprintf(out_path, sizeof(out_path), "%s/QHMI_RingList4G.qml", out_dir);
    if (write_entire_file(out_path, rl4_patched, strlen(rl4_patched)) != 0) goto sfail;

    snprintf(out_path, sizeof(out_path), "%s/main_AW.qml", out_dir);
    if (write_entire_file(out_path, maw_patched, strlen(maw_patched)) != 0) goto sfail;

    char meta[1024];
    int mlen = snprintf(
        meta, sizeof(meta),
        "SPLITPATCH_VER=4\n"
        "STOCK_RINGLIST_SHA=%s\n"
        "STOCK_RINGLIST4G_SHA=%s\n"
        "STOCK_MAIN_AW_SHA=%s\n"
        "STOCK_SCREENMAIN_AW_SHA=%s\n",
        rl_sha, rl4_sha, maw_sha, saw_sha
    );
    snprintf(out_path, sizeof(out_path), "%s/qml_stock.sha256", out_dir);
    if (mlen <= 0 || mlen >= (int)sizeof(meta) ||
        write_entire_file(out_path, meta, (size_t)mlen) != 0) goto sfail;

    printf("Patched Split-Screen QML written to %s\n", out_dir);
    printf("  QHMI_RingList.qml stock sha: %.16s\n", rl_sha);
    printf("  QHMI_RingList4G.qml stock sha: %.16s\n", rl4_sha);
    printf("  main_AW.qml stock sha: %.16s\n", maw_sha);
    printf("  QHMI_PHEVWidget_ScreenMain_AW.qml stock sha: %.16s\n", saw_sha);

    free(rl_patched); free(rl4_patched); free(maw_patched);
    return 0;

sfail:
    free(rl_patched); free(rl4_patched); free(maw_patched);
    return 1;
}

static char *patch_osd_main(char *src) {
    const char *hdr_anchor =
        "Image {\n"
        "    id : main\n"
        "    x: 0; y: 0; width: DEVICE_WIDTH; height: ConstantModel.STATUSBAR_HEIGHT\n";
    const char *hdr_inject =
        "Image {\n"
        "    id : main\n"
        "    x: 0; y: 0; width: DEVICE_WIDTH; height: ConstantModel.STATUSBAR_HEIGHT\n"
        "    property bool ioniqMuteImsOsd: false\n"
        "    property bool ioniqMuteBattOsd: false\n"
        "    function ioniqRefreshMuteIms() {\n"
        "        var xhr = new XMLHttpRequest()\n"
        "        xhr.onreadystatechange = function() {\n"
        "            if (xhr.readyState !== XMLHttpRequest.DONE) return\n"
        "            if (xhr.responseText && xhr.responseText.length > 0) {\n"
        "                ioniqMuteImsOsd = (\"\" + xhr.responseText).replace(/\\s+/g, \"\") === \"1\"\n"
        "            }\n"
        "        }\n"
        "        try { xhr.open(\"GET\", \"file:///rw_data/ioniqapp/mute_ims_osd\", true); xhr.send(null) } catch (e) {}\n"
        "    }\n"
        "    function ioniqIsBattOsd() {\n"
        "        if (!ioniqMuteBattOsd) return false\n"
        "        try { if (AppOSDEngine.getMode() === 120) return true } catch (e) {}\n"
        "        try {\n"
        "            var sb = \"\" + AppOSDEngine.getStringB()\n"
        "            if (sb === \"STR_HOME_BATTERY_DISCHARG_WARNING\" || sb.indexOf(\"BATTERY_DISCHARG\") >= 0) return true\n"
        "        } catch (e) {}\n"
        "        try {\n"
        "            var sa = \"\" + AppOSDEngine.getStringA()\n"
        "            if (sa === \"STR_HOME_BATTERY_DISCHARG_WARNING\" || sa.indexOf(\"BATTERY_DISCHARG\") >= 0) return true\n"
        "        } catch (e) {}\n"
        "        return false\n"
        "    }\n"
        "    function ioniqDropBattOsd(isBase) {\n"
        "        try { AppOSDEngine.disChargeOSDStop() } catch (e) {}\n"
        "        try { AppOSDEngine.osdTimeOut(DISPLAY, isBase ? 0 : 1, AppOSDEngine.getId(), 0) } catch (e) {}\n"
        "        try { AppOSDEngine.priorityOsdTimeOut() } catch (e) {}\n"
        "    }\n"
        "    Component.onCompleted: ioniqRefreshMuteIms()\n"
        "    Timer {\n"
        "        id: ioniqMuteImsTimer\n"
        "        interval: 5000\n"
        "        repeat: true\n"
        "        running: true\n"
        "        onTriggered: ioniqRefreshMuteIms()\n"
        "    }\n";
    src = replace_exact(src, hdr_anchor, hdr_inject, 1, "mainOSD root header");
    if (!src) return NULL;

    const char *data_anchor =
        "            console.log(\"data\");\n"
        "            osdLoader.source = \"\"\n";
    const char *data_inject =
        "            console.log(\"data\");\n"
        "            if (ioniqMuteImsOsd && AppOSDEngine.getId() === 61 && AppOSDEngine.getInfo() === 24 && AppOSDEngine.getEvent() === 50) {\n"
        "                AppOSDEngine.osdTimeOut(DISPLAY, 1, 61, 0)\n"
        "                return\n"
        "            }\n"
        "            if (ioniqIsBattOsd()) {\n"
        "                osdLoader.source = \"\"\n"
        "                osdLoader.visible = false\n"
        "                ioniqDropBattOsd(false)\n"
        "                return\n"
        "            }\n"
        "            osdLoader.source = \"\"\n";
    src = replace_exact(src, data_anchor, data_inject, 1, "mainOSD onOsdData guard");
    if (!src) return NULL;

    const char *upd_anchor =
        "            if(updateId !== AppOSDEngine.getId() || specification !== AppOSDEngine.getSpec())\n"
        "                return\n"
        "\n"
        "            osdLoader.source = \"\"\n";
    const char *upd_inject =
        "            if(updateId !== AppOSDEngine.getId() || specification !== AppOSDEngine.getSpec())\n"
        "                return\n"
        "\n"
        "            if (ioniqIsBattOsd()) {\n"
        "                osdLoader.source = \"\"\n"
        "                osdLoader.visible = false\n"
        "                ioniqDropBattOsd(false)\n"
        "                return\n"
        "            }\n"
        "            osdLoader.source = \"\"\n";
    src = replace_exact(src, upd_anchor, upd_inject, 1, "mainOSD onOsdUpdate guard");
    if (!src) return NULL;

    const char *base_anchor =
        "            osdBaseLoader.source = \"\"\n"
        "\n"
        "            osdLoader.source = \"\"\n";
    const char *base_inject =
        "            if (ioniqIsBattOsd()) {\n"
        "                osdBaseLoader.source = \"\"\n"
        "                osdBaseLoader.visible = false\n"
        "                ioniqDropBattOsd(true)\n"
        "                return\n"
        "            }\n"
        "            osdBaseLoader.source = \"\"\n"
        "\n"
        "            osdLoader.source = \"\"\n";
    src = replace_exact(src, base_anchor, base_inject, 1, "mainOSD onOsdBaseData guard");
    return src;
}

static char *patch_ev_battery(char *src, const char *ui_base) {
    const char *prop_anchor =
        "    property bool checkDayGui: AppHomeModel.dayLightSuffix === \"#GUI_DAY\"\n";
    const char *prop_inject =
        "    property bool checkDayGui: AppHomeModel.dayLightSuffix === \"#GUI_DAY\"\n"
        "    property bool ioniqEv6Home: false\n"
        "    function ioniqRefreshEv6Home() {\n"
        "        var xhr = new XMLHttpRequest()\n"
        "        xhr.onreadystatechange = function() {\n"
        "            if (xhr.readyState !== XMLHttpRequest.DONE) return\n"
        "            ioniqEv6Home = (\"\" + xhr.responseText).replace(/\\s+/g, \"\") === \"1\"\n"
        "        }\n"
        "        try { xhr.open(\"GET\", \"file:///rw_data/ioniqapp/ev6_home\", true); xhr.send(null) } catch (e) {}\n"
        "    }\n"
        "    Component.onCompleted: ioniqRefreshEv6Home()\n"
        "    onVisibleChanged: if (visible) ioniqRefreshEv6Home()\n"
        "    Timer {\n"
        "        id: ioniqEv6HomeTimer\n"
        "        interval: 5000\n"
        "        repeat: true\n"
        "        running: root.visible && !(typeof AppHomeModel !== \"undefined\" && AppHomeModel.isAtOtherApp)\n"
        "        onTriggered: ioniqRefreshEv6Home()\n"
        "    }\n";
    src = replace_exact(src, prop_anchor, prop_inject, 1, "QButtonBatteryHomeItemEco3 properties");
    if (!src) return NULL;

    const char *bg_anchor =
        "     Q_ThemeImage {\n"
        "        id: img_battery_bg_nor_war\n"
        "        themeSource: isNor ? defineModel.home_ic_battery_bg_nor.replace(\"@\", getImgType()) : defineModel.home_ic_battery_bg_war.replace(\"@\", getImgType())\n"
        "        height: sourceSize.height\n"
        "        width: sourceSize.width\n"
        "    }\n";
    char bg_inject[1024];
    snprintf(bg_inject, sizeof(bg_inject),
        "     Q_ThemeImage {\n"
        "        id: img_battery_bg_nor_war\n"
        "        themeSource: isNor ? defineModel.home_ic_battery_bg_nor.replace(\"@\", getImgType()) : defineModel.home_ic_battery_bg_war.replace(\"@\", getImgType())\n"
        "        height: sourceSize.height\n"
        "        width: sourceSize.width\n"
        "        opacity: root.ioniqEv6Home ? 0 : 1\n"
        "    }\n"
        "\n"
        "     Image {\n"
        "        id: img_battery_bg_ev6\n"
        "        visible: root.ioniqEv6Home\n"
        "        source: root.ioniqEv6Home ? (isNor ? \"%s/ev6_home_nor.png\" : \"%s/ev6_home_war.png\") : \"\"\n"
        "        width: img_battery_bg_nor_war.width\n"
        "        height: img_battery_bg_nor_war.height\n"
        "        asynchronous: true\n"
        "        cache: true\n"
        "    }\n", ui_base, ui_base);
    src = replace_exact(src, bg_anchor, bg_inject, 1, "QButtonBatteryHomeItemEco3 bg");
    if (!src) return NULL;

    const char *cov_anchor =
        "     Q_ThemeImage {\n"
        "        id: img_battery_cover\n"
        "        themeSource: defineModel.home_ic_battery_cover.replace(\"@\", getImgType())\n"
        "        height: sourceSize.height\n"
        "        width: sourceSize.width\n"
        "    }\n";
    char cov_inject[1024];
    snprintf(cov_inject, sizeof(cov_inject),
        "     Q_ThemeImage {\n"
        "        id: img_battery_cover\n"
        "        themeSource: defineModel.home_ic_battery_cover.replace(\"@\", getImgType())\n"
        "        height: sourceSize.height\n"
        "        width: sourceSize.width\n"
        "        opacity: root.ioniqEv6Home ? 0 : 1\n"
        "    }\n"
        "\n"
        "     Image {\n"
        "        id: img_battery_cover_ev6\n"
        "        visible: root.ioniqEv6Home\n"
        "        source: root.ioniqEv6Home ? \"%s/ev6_home_cover.png\" : \"\"\n"
        "        width: img_battery_cover.width\n"
        "        height: img_battery_cover.height\n"
        "        asynchronous: true\n"
        "        cache: true\n"
        "    }\n", ui_base);
    src = replace_exact(src, cov_anchor, cov_inject, 1, "QButtonBatteryHomeItemEco3 cover");
    return src;
}

int main(int argc, char **argv) {
    if (argc >= 2 && strcmp(argv[1], "--osd") == 0) {
        if (argc != 4) {
            fprintf(stderr, "Usage: %s --osd <in_mainOSD.qml> <out_mainOSD.qml>\n", argv[0]);
            return 2;
        }
        size_t osd_len = 0;
        char *osd_raw = read_entire_file(argv[2], &osd_len);
        if (!osd_raw) return 1;
        char osd_sha[65];
        sha256_bytes((const uint8_t *)osd_raw, osd_len, osd_sha);
        char *osd_patched = patch_osd_main(osd_raw);
        if (!osd_patched) return 1;
        int wrc = write_entire_file(argv[3], osd_patched, strlen(osd_patched));
        free(osd_patched);
        if (wrc != 0) return 1;
        printf("  mainOSD.qml stock sha: %.16s\n", osd_sha);
        return 0;
    }
    if (argc >= 2 && strcmp(argv[1], "--fsync") == 0) {
        int rc = 0;
        for (int i = 2; i < argc; i++) {
            const char *p = argv[i];
            if (!p || !p[0]) continue;
            int fd = open(p, O_RDWR);
            if (fd < 0) fd = open(p, O_RDONLY);
            if (fd < 0) {
                rc = 1;
                continue;
            }
            if (fsync(fd) != 0) rc = 1;
            close(fd);
        }
        return rc;
    }
    if (argc >= 2 && strcmp(argv[1], "--split") == 0) {
        if (argc != 5) {
            fprintf(stderr,
                    "Usage: %s --split <AssistantWindow_components_dir> <ElectricityUseWidget_qml_dir> <out_dir>\n",
                    argv[0]);
            return 2;
        }
        return run_split_mode(argv[2], argv[3], argv[4]);
    }
    if (argc < 3) {
        fprintf(stderr,
                "Usage: %s <AppHomeScreen_qml_eco3.0_dir> <out_dir> "
                "[AppStandbyClock_qml_eco3.0_dir] [Statusbar_qml_eco3.0_dir] [ui_base_url] [addons_dir]\n",
                argv[0]);
        return 2;
    }
    const char *qml_dir = argv[1];
    const char *out_dir = argv[2];
    const char *standby_dir = (argc >= 4 && argv[3][0]) ? argv[3] : "";
    const char *statusbar_dir = (argc >= 5 && argv[4][0]) ? argv[4] : "";
    const char *ui_base = (argc >= 6 && argv[5][0]) ? argv[5] : "file:///rw_data/ioniqapp/ui";
    load_addons((argc >= 7 && argv[6][0]) ? argv[6] : "/rw_data/ioniqapp/addons");
    const char *osd_dir = (argc >= 8 && argv[7][0]) ? argv[7] : "";

    char f_menu[1024], f_home[1024];
    snprintf(f_menu, sizeof(f_menu), "%s/component/QMenuPageNoDrag.qml", qml_dir);
    snprintf(f_home, sizeof(f_home), "%s/HomeScreen/QHMI_HomeScreenMain_Advanced.qml", qml_dir);

    size_t menu_len = 0, home_len = 0;
    char *menu_raw = read_entire_file(f_menu, &menu_len);
    if (!menu_raw) return 1;
    char *home_raw = read_entire_file(f_home, &home_len);
    if (!home_raw) { free(menu_raw); return 1; }

    char menu_sha[65], home_sha[65];
    sha256_bytes((const uint8_t *)menu_raw, menu_len, menu_sha);
    sha256_bytes((const uint8_t *)home_raw, home_len, home_sha);

    char *menu_patched = patch_menu_page(menu_raw, ui_base);
    if (menu_patched && g_addons) menu_patched = add_addons_menu(menu_patched, ui_base);
    if (!menu_patched) { free(home_raw); return 1; }
    char *home_patched = patch_home_main(home_raw, ui_base);
    if (home_patched && g_addons) home_patched = add_addons_home(home_patched);
    if (!home_patched) { free(menu_patched); return 1; }

    char cp_sha[65] = "", cs_sha[65] = "", sb_sha[65] = "", evbat_sha[65] = "", osd_sha[65] = "";
    char *cp_patched = NULL, *cs_patched = NULL, *sb_patched = NULL, *sb_noev = NULL;
    char *evbat_patched = NULL, *osd_patched = NULL;

    {
        char f_evbat[1024];
        snprintf(f_evbat, sizeof(f_evbat), "%s/component/QButtonBatteryHomeItemEco3.qml", qml_dir);
        if (file_exists(f_evbat)) {
            size_t len = 0;
            char *raw = read_entire_file(f_evbat, &len);
            if (raw) {
                char tmp_sha[65];
                sha256_bytes((const uint8_t *)raw, len, tmp_sha);
                evbat_patched = patch_ev_battery(raw, ui_base);
                if (evbat_patched) {
                    memcpy(evbat_sha, tmp_sha, sizeof(evbat_sha));
                } else {
                    fprintf(stderr, "WARN: skipping optional QButtonBatteryHomeItemEco3.qml\n");
                }
            }
        }
    }

    if (osd_dir[0]) {
        char f_osd[1024];
        snprintf(f_osd, sizeof(f_osd), "%s/mainOSD.qml", osd_dir);
        if (file_exists(f_osd)) {
            size_t len = 0;
            char *raw = read_entire_file(f_osd, &len);
            if (raw) {
                char tmp_sha[65];
                sha256_bytes((const uint8_t *)raw, len, tmp_sha);
                osd_patched = patch_osd_main(raw);
                if (osd_patched) {
                    memcpy(osd_sha, tmp_sha, sizeof(osd_sha));
                } else {
                    fprintf(stderr, "WARN: skipping optional mainOSD.qml\n");
                }
            }
        }
    }

    if (standby_dir[0]) {
        char f_cp[1024], f_cs[1024];
        snprintf(f_cp, sizeof(f_cp), "%s/Screen_AppStandbyClock_Confirm_Profile.qml", standby_dir);
        snprintf(f_cs, sizeof(f_cs), "%s/Screen_AppStandbyClock_Confirm.qml", standby_dir);
        if (file_exists(f_cp)) {
            size_t len = 0;
            char *raw = read_entire_file(f_cp, &len);
            if (!raw) goto fail;
            sha256_bytes((const uint8_t *)raw, len, cp_sha);
            cp_patched = patch_confirm_profile(raw);
            if (!cp_patched) goto fail;
        } else {
            fprintf(stderr, "ERROR: Missing firmware QML file: %s\n", f_cp);
            goto fail;
        }
        if (file_exists(f_cs)) {
            size_t len = 0;
            char *raw = read_entire_file(f_cs, &len);
            if (!raw) goto fail;
            sha256_bytes((const uint8_t *)raw, len, cs_sha);
            cs_patched = patch_confirm_simple(raw);
            if (!cs_patched) goto fail;
        } else {
            fprintf(stderr, "ERROR: Missing firmware QML file: %s\n", f_cs);
            goto fail;
        }
    }

    if (statusbar_dir[0]) {
        char f_sb[1024];
        snprintf(f_sb, sizeof(f_sb), "%s/main.qml", statusbar_dir);
        if (!file_exists(f_sb)) {
            fprintf(stderr, "ERROR: Missing firmware Statusbar QML file: %s\n", f_sb);
            goto fail;
        }
        size_t len = 0;
        char *raw = read_entire_file(f_sb, &len);
        if (!raw) goto fail;
        sha256_bytes((const uint8_t *)raw, len, sb_sha);
        char *raw_noev = strdup(raw);
        sb_patched = patch_statusbar(raw, ui_base, 1);
        sb_noev = patch_statusbar(raw_noev, ui_base, 0);
        if (!sb_patched || !sb_noev) goto fail;
    }

    if (mkdir_p(out_dir) != 0) {
        fprintf(stderr, "ERROR: Cannot create output directory: %s\n", out_dir);
        goto fail;
    }

    char out_path[1024];
    snprintf(out_path, sizeof(out_path), "%s/QMenuPageNoDrag.qml", out_dir);
    if (write_entire_file(out_path, menu_patched, strlen(menu_patched)) != 0) goto fail;

    snprintf(out_path, sizeof(out_path), "%s/QHMI_HomeScreenMain_Advanced.qml", out_dir);
    if (write_entire_file(out_path, home_patched, strlen(home_patched)) != 0) goto fail;

    if (evbat_patched) {
        snprintf(out_path, sizeof(out_path), "%s/QButtonBatteryHomeItemEco3.qml", out_dir);
        if (write_entire_file(out_path, evbat_patched, strlen(evbat_patched)) != 0) goto fail;
        printf("  QButtonBatteryHomeItemEco3.qml stock sha: %.16s\n", evbat_sha);
    }
    if (osd_patched) {
        snprintf(out_path, sizeof(out_path), "%s/mainOSD.qml", out_dir);
        if (write_entire_file(out_path, osd_patched, strlen(osd_patched)) != 0) goto fail;
        printf("  mainOSD.qml stock sha: %.16s\n", osd_sha);
    }
    if (cp_patched) {
        snprintf(out_path, sizeof(out_path), "%s/Screen_AppStandbyClock_Confirm_Profile.qml", out_dir);
        if (write_entire_file(out_path, cp_patched, strlen(cp_patched)) != 0) goto fail;
        printf("  Screen_AppStandbyClock_Confirm_Profile.qml stock sha: %.16s\n", cp_sha);
    }
    if (cs_patched) {
        snprintf(out_path, sizeof(out_path), "%s/Screen_AppStandbyClock_Confirm.qml", out_dir);
        if (write_entire_file(out_path, cs_patched, strlen(cs_patched)) != 0) goto fail;
        printf("  Screen_AppStandbyClock_Confirm.qml stock sha: %.16s\n", cs_sha);
    }
    if (sb_patched) {
        snprintf(out_path, sizeof(out_path), "%s/Statusbar_main.qml", out_dir);
        if (write_entire_file(out_path, sb_patched, strlen(sb_patched)) != 0) goto fail;
        snprintf(out_path, sizeof(out_path), "%s/Statusbar_main_noev.qml", out_dir);
        if (write_entire_file(out_path, sb_noev, strlen(sb_noev)) != 0) goto fail;
        printf("  Statusbar/main.qml stock sha: %.16s\n", sb_sha);
    }

    char meta[1536];
    int mlen = snprintf(meta, sizeof(meta),
                        "QMLPATCH_VER=16\n"
                        "STOCK_MENU_SHA=%s\n"
                        "STOCK_HOME_SHA=%s\n",
                        menu_sha, home_sha);
    if (evbat_sha[0]) mlen += snprintf(meta + mlen, sizeof(meta) - (size_t)mlen, "STOCK_EVBAT_SHA=%s\n", evbat_sha);
    if (osd_sha[0]) mlen += snprintf(meta + mlen, sizeof(meta) - (size_t)mlen, "STOCK_OSD_SHA=%s\n", osd_sha);
    if (cp_sha[0]) mlen += snprintf(meta + mlen, sizeof(meta) - (size_t)mlen, "STOCK_CONFIRM_PROFILE_SHA=%s\n", cp_sha);
    if (cs_sha[0]) mlen += snprintf(meta + mlen, sizeof(meta) - (size_t)mlen, "STOCK_CONFIRM_SHA=%s\n", cs_sha);
    if (sb_sha[0]) mlen += snprintf(meta + mlen, sizeof(meta) - (size_t)mlen, "STOCK_STATUSBAR_SHA=%s\n", sb_sha);

    snprintf(out_path, sizeof(out_path), "%s/qml_stock.sha256", out_dir);
    if (write_entire_file(out_path, meta, (size_t)mlen) != 0) goto fail;

    printf("Patched QML written to %s\n", out_dir);
    printf("  QMenuPageNoDrag.qml stock sha: %.16s\n", menu_sha);
    printf("  QHMI_HomeScreenMain_Advanced.qml stock sha: %.16s\n", home_sha);

    free(menu_patched);
    free(home_patched);
    free(cp_patched);
    free(cs_patched);
    free(sb_patched);
    free(sb_noev);
    free(evbat_patched);
    free(osd_patched);
    return 0;

fail:
    free(menu_patched);
    free(home_patched);
    free(cp_patched);
    free(cs_patched);
    free(sb_patched);
    free(sb_noev);
    free(evbat_patched);
    free(osd_patched);
    return 1;
}
