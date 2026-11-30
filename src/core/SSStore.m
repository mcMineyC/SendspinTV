// See SSStore.h.

#import "SSStore.h"
#import "SSLog.h"
#include "SSCrypto.h"
#include "SSNoise.h"
#include <float.h>
#include <sys/stat.h>

NSString *const SSSettingsChanged = @"SSSettingsChanged";

#define SS_MAX_RECORDS 8     // the spec asks for at least 5

static NSString *gStorePath;

@implementation SSPairingRecord
@end

@implementation SSStore {
    NSMutableDictionary *_d;
    NSData *_priv, *_pub, *_ppsk;
}

+ (void)setPath:(NSString *)path { gStorePath = [path copy]; }

+ (SSStore *)shared {
    static SSStore *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[SSStore alloc] init]; });
    return s;
}

- (NSString *)path {
#if TARGET_OS_IPHONE
    return gStorePath ?: @"/var/mobile/Library/Preferences/org.sendspin.atv3.json";
#else
    return gStorePath ?: [NSTemporaryDirectory() stringByAppendingPathComponent:@"sendspintv-store.json"];
#endif
}

- (instancetype)init {
    if ((self = [super init])) {
        NSData *data = [NSData dataWithContentsOfFile:[self path]];
        id obj = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
        _d = [obj isKindOfClass:[NSMutableDictionary class]] ? obj : [NSMutableDictionary dictionary];
        BOOL dirty = NO;
        _priv = [SSStore unb64url:_d[@"identity_key"]];
        if (_priv.length != 32) {
            uint8_t k[32];
            ss_random(k, 32);
            _priv = [NSData dataWithBytes:k length:32];
            ss_wipe(k, 32);
            _d[@"identity_key"] = [SSStore b64url:_priv];
            dirty = YES;
            SSLog(@"store: created a new identity");
        }
        uint8_t pub[32];
        ss_x25519_public(pub, _priv.bytes);
        _pub = [NSData dataWithBytes:pub length:32];
        _ppsk = [SSStore unb64url:_d[@"pairing_psk"]];
        if (_ppsk.length != 32) { [self newPairingPSK]; dirty = YES; }
        if (!_d[@"unpaired_access"]) _d[@"unpaired_access"] = @YES;
        if (!_d[@"auto_show"]) _d[@"auto_show"] = @YES;
        if (!_d[@"volume"]) _d[@"volume"] = @80;
        if (dirty) [self save];
    }
    return self;
}

- (void)newPairingPSK {
    uint8_t k[32];
    // A pairing PSK equal to the Sentinel would be a protocol error; vanishingly unlikely, still checked.
    do { ss_random(k, 32); } while (ss_ct_equal(k, SS_SENTINEL_PSK, 32));
    _ppsk = [NSData dataWithBytes:k length:32];
    ss_wipe(k, 32);
    _d[@"pairing_psk"] = [SSStore b64url:_ppsk];
}

- (void)save {
    NSData *data;
    @synchronized (self) {
        data = [NSJSONSerialization dataWithJSONObject:_d options:NSJSONWritingPrettyPrinted error:nil];
    }
    NSString *p = [self path], *tmp = [p stringByAppendingString:@".tmp"];
    [[NSFileManager defaultManager] createDirectoryAtPath:[p stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:nil];
    if ([data writeToFile:tmp atomically:NO]) {
        chmod(tmp.fileSystemRepresentation, 0600);
        rename(tmp.fileSystemRepresentation, p.fileSystemRepresentation);
    } else {
        SSLog(@"store: could not write %@", p);
    }
}

- (void)changed {
    [self save];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:SSSettingsChanged object:self];
    });
}

// ---- identity ----
- (NSData *)identityPrivate { return _priv; }
- (NSData *)identityPublic { return _pub; }
- (NSString *)clientId { return [SSStore b64url:_pub]; }
- (NSData *)pairingPSK { @synchronized (self) { return _ppsk; } }
- (NSString *)pairingToken { return [SSStore tokenForKey:_pub psk:self.pairingPSK]; }

- (void)regeneratePairingPSK {
    @synchronized (self) { [self newPairingPSK]; }
    [self changed];
}

// ---- records ----
- (SSPairingRecord *)recordFrom:(NSDictionary *)d {
    SSPairingRecord *r = [[SSPairingRecord alloc] init];
    r.serverId = d[@"server_id"];
    r.psk = [SSStore unb64url:d[@"psk"]];
    r.serverName = d[@"name"];
    r.lastUsed = [d[@"last_used"] doubleValue];
    return r.psk.length == 32 && r.serverId.length ? r : nil;
}

- (NSArray *)records {
    NSMutableArray *out = [NSMutableArray array];
    @synchronized (self) {
        for (NSDictionary *d in _d[@"records"] ?: @[]) {
            SSPairingRecord *r = [d isKindOfClass:[NSDictionary class]] ? [self recordFrom:d] : nil;
            if (r) [out addObject:r];
        }
    }
    [out sortUsingComparator:^NSComparisonResult(SSPairingRecord *a, SSPairingRecord *b) {
        return a.lastUsed > b.lastUsed ? NSOrderedAscending : a.lastUsed < b.lastUsed ? NSOrderedDescending : NSOrderedSame;
    }];
    return out;
}

- (SSPairingRecord *)recordForServer:(NSString *)serverId {
    for (SSPairingRecord *r in [self records]) if ([r.serverId isEqualToString:serverId]) return r;
    return nil;
}

- (SSPairingRecord *)recordForPskId:(NSData *)pskId {
    for (SSPairingRecord *r in [self records]) {
        uint8_t id_[32];
        ss_psk_id(id_, r.psk.bytes);
        if (pskId.length == 32 && ss_ct_equal(id_, pskId.bytes, 32)) return r;
    }
    return nil;
}

- (void)saveRecord:(NSString *)serverId psk:(NSData *)psk name:(NSString *)name keepingServer:(NSString *)openServer {
    @synchronized (self) {
        NSMutableArray *list = [NSMutableArray array];
        for (NSDictionary *d in _d[@"records"] ?: @[])
            if ([d isKindOfClass:[NSDictionary class]] && ![d[@"server_id"] isEqual:serverId]) [list addObject:d];
        // At capacity, evict the least recently used record that isn't backing an open connection.
        while (list.count >= SS_MAX_RECORDS) {
            NSUInteger victim = NSNotFound;
            double oldest = DBL_MAX;
            for (NSUInteger i = 0; i < list.count; i++) {
                if ([list[i][@"server_id"] isEqual:openServer]) continue;
                double t = [list[i][@"last_used"] doubleValue];
                if (t < oldest) { oldest = t; victim = i; }
            }
            if (victim == NSNotFound) break;
            SSLog(@"store: evicting pairing record for %@", list[victim][@"name"]);
            [list removeObjectAtIndex:victim];
        }
        [list addObject:@{@"server_id": serverId, @"psk": [SSStore b64url:psk], @"name": name ?: @"",
                          @"last_used": @([NSDate timeIntervalSinceReferenceDate])}];
        _d[@"records"] = list;
    }
    [self changed];
}

- (void)removeRecord:(NSString *)serverId {
    @synchronized (self) {
        NSMutableArray *list = [NSMutableArray array];
        for (NSDictionary *d in _d[@"records"] ?: @[])
            if ([d isKindOfClass:[NSDictionary class]] && ![d[@"server_id"] isEqual:serverId]) [list addObject:d];
        _d[@"records"] = list;
    }
    [self changed];
}

- (void)touchRecord:(NSString *)serverId name:(NSString *)name {
    @synchronized (self) {
        NSMutableArray *list = [NSMutableArray array];
        for (NSDictionary *d in _d[@"records"] ?: @[]) {
            if (![d isKindOfClass:[NSDictionary class]]) continue;
            if ([d[@"server_id"] isEqual:serverId]) {
                NSMutableDictionary *m = [d mutableCopy];
                m[@"last_used"] = @([NSDate timeIntervalSinceReferenceDate]);
                if (name.length) m[@"name"] = name;
                [list addObject:m];
            } else {
                [list addObject:d];
            }
        }
        _d[@"records"] = list;
    }
    [self save];
}

// ---- simple values ----
- (id)get:(NSString *)k { @synchronized (self) { return _d[k]; } }
- (void)set:(NSString *)k value:(id)v {
    @synchronized (self) {
        if ([_d[k] isEqual:v]) return;
        if (v) _d[k] = v; else [_d removeObjectForKey:k];
    }
    [self changed];
}

- (NSString *)lastPlaybackServer { return [self get:@"last_playback_server"]; }
- (void)setLastPlaybackServer:(NSString *)s { [self set:@"last_playback_server" value:s]; }
- (NSString *)playerName { NSString *n = [self get:@"name"]; return n.length ? n : @"Apple TV"; }
- (void)setPlayerName:(NSString *)n { [self set:@"name" value:n]; }
- (BOOL)configured { return [[self get:@"configured"] boolValue]; }
- (void)setConfigured:(BOOL)c { [self set:@"configured" value:@(c)]; }
- (NSInteger)volume { return MAX(0, MIN(100, [[self get:@"volume"] integerValue])); }
- (void)setVolume:(NSInteger)v { [self set:@"volume" value:@(MAX(0, MIN(100, v)))]; }
- (BOOL)muted { return [[self get:@"muted"] boolValue]; }
- (void)setMuted:(BOOL)m { [self set:@"muted" value:@(m)]; }
- (NSInteger)outputDelayMs { return MAX(0, MIN(5000, [[self get:@"output_delay_ms"] integerValue])); }
- (void)setOutputDelayMs:(NSInteger)d { [self set:@"output_delay_ms" value:@(MAX(0, MIN(5000, d)))]; }
- (BOOL)unpairedAccess { return [[self get:@"unpaired_access"] boolValue]; }
- (void)setUnpairedAccess:(BOOL)u { [self set:@"unpaired_access" value:@(u)]; }
- (BOOL)autoShow { return [[self get:@"auto_show"] boolValue]; }
- (void)setAutoShow:(BOOL)a { [self set:@"auto_show" value:@(a)]; }

// ---- encodings ----
+ (NSString *)b64url:(NSData *)data {
    if (!data) return nil;
    char *buf = malloc(data.length * 4 / 3 + 4);
    ss_b64url_encode(buf, data.bytes, data.length);
    NSString *s = [NSString stringWithUTF8String:buf];
    free(buf);
    return s;
}

+ (NSData *)unb64url:(NSString *)s {
    if (![s isKindOfClass:[NSString class]]) return nil;
    const char *c = s.UTF8String;
    size_t n = strlen(c);
    NSMutableData *out = [NSMutableData dataWithLength:n * 3 / 4 + 3];
    long got = ss_b64url_decode(out.mutableBytes, c, n);
    if (got < 0) return nil;
    out.length = (NSUInteger)got;
    return out;
}

// Pairing token v0: "SP:0" + base32(client_key || pairing_psk), no padding, '2' -> '9'.
+ (NSString *)tokenForKey:(NSData *)key psk:(NSData *)psk {
    NSMutableData *p = [key mutableCopy];
    [p appendData:psk];
    static const char alpha[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    NSMutableString *s = [NSMutableString stringWithString:@"SP:0"];
    const uint8_t *b = p.bytes;
    uint32_t acc = 0;
    int bits = 0;
    for (NSUInteger i = 0; i < p.length; i++) {
        acc = (acc << 8) | b[i];
        bits += 8;
        while (bits >= 5) { bits -= 5; [s appendFormat:@"%c", alpha[(acc >> bits) & 31]]; }
    }
    if (bits) [s appendFormat:@"%c", alpha[(acc << (5 - bits)) & 31]];
    NSString *body = [[s substringFromIndex:4] stringByReplacingOccurrencesOfString:@"2" withString:@"9"];
    return [@"SP:0" stringByAppendingString:body];
}

@end
