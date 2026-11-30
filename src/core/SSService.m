// See SSService.h. Section references are to the Sendspin spec.

#import "SSService.h"
#import "SSAudio.h"
#import "SSLog.h"
#import "SSStore.h"
#import "SSWebSocket.h"
#include "SSCrypto.h"
#include "SSNoise.h"
#include "SSTimeFilter.h"

NSString *const SSStateChanged = @"SSStateChanged";
NSString *const SSPlaybackArrived = @"SSPlaybackArrived";

#define SS_VERSION @"1.0.0"
#define SS_PORT 8928
#define SS_PATH @"/sendspin"
#define SS_RATE 48000
#define SS_CHANNELS 2
#define SS_BUFFER_CAPACITY (2 * 1024 * 1024)     // ~10 s of 48 kHz stereo PCM
#define SS_LEAD_MS 500
#define SS_MIN_BUFFER_MS 250
#define SS_ART_PX 640
#define SS_MAX_PROVISIONAL 3

static NSArray *SSKnownActivities(id v) {
    NSMutableArray *out = [NSMutableArray array];
    if (![v isKindOfClass:[NSArray class]]) return out;
    for (id a in v)
        if ([a isKindOfClass:[NSString class]] && ([a isEqual:@"playback"] || [a isEqual:@"pairing"]) && ![out containsObject:a])
            [out addObject:a];
    return out;
}

static int SSRank(NSArray *activities) {
    if ([activities containsObject:@"playback"]) return 2;
    if ([activities containsObject:@"pairing"]) return 1;
    return 0;
}

static BOOL SSIsB64url43(id v) {
    if (![v isKindOfClass:[NSString class]] || [v length] != 43) return NO;
    return [SSStore unb64url:v].length == 32;
}

static NSString *SSTruncUTF8(NSString *s, NSUInteger maxBytes) {
    while ([s lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > maxBytes)
        s = [s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:s.length - 1].location];
    return s;
}

static inline int64_t SSBE64(const uint8_t *p) {
    uint64_t v = 0;
    for (int i = 0; i < 8; i++) v = (v << 8) | p[i];
    return (int64_t)v;
}
static inline uint32_t SSBE32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

// ---- state mirror ---------------------------------------------------------------------
@implementation SSNowState

- (BOOL)isPlaying { return self.connected && [self.playbackState isEqual:@"playing"]; }

- (BOOL)canCommand:(NSString *)cmd {
    NSArray *c = self.controller[@"supported_commands"];
    return [c isKindOfClass:[NSArray class]] && [c containsObject:cmd];
}

- (double)trackDurationMs {
    NSDictionary *p = self.metadata[@"progress"];
    return [p isKindOfClass:[NSDictionary class]] ? [p[@"track_duration"] doubleValue] : 0;
}

- (double)trackPositionMs {
    NSDictionary *p = self.metadata[@"progress"];
    if (![p isKindOfClass:[NSDictionary class]]) return -1;
    ss_clock_snapshot s;
    ss_clock_read([SSAudio clock], &s);
    double nowServer = s.count ? (double)ss_server_time(&s, ss_now_us()) : 0;
    double ts = [self.metadata[@"timestamp"] doubleValue];
    double pos = [p[@"track_progress"] doubleValue];
    if (s.count && ts > 0) pos += (nowServer - ts) * [p[@"playback_speed"] doubleValue] / 1e6;
    double dur = [p[@"track_duration"] doubleValue];
    if (dur > 0) pos = MIN(pos, dur);
    return MAX(pos, 0);
}

@end

// ---- session ----------------------------------------------------------------------
typedef NS_ENUM(int, SSPhase) {
    SSPhaseServerInit,     // sent client/init, waiting for server/init
    SSPhaseNoise1,         // waiting for Noise message 1
    SSPhaseHello,          // transport mode, waiting for server/hello
    SSPhaseActivate,       // sent client/hello, waiting for the first server/activate
    SSPhaseActive,
    SSPhaseDead,
};

@class SSSession;

@interface SSService ()
@property (nonatomic, readonly) dispatch_queue_t q;
- (BOOL)arbitrate:(SSSession *)s activities:(NSArray *)acts;
- (void)sessionEnded:(SSSession *)s;
- (BOOL)isAdmitted:(SSSession *)s;
- (void)ui:(void (^)(SSNowState *st))block;
- (void)issue:(NSString *)text;
@end

@interface SSSession : NSObject
- (instancetype)initWithSocket:(SSWSConnection *)ws service:(SSService *)svc;
- (void)begin;
@property (nonatomic, readonly) NSString *serverId, *serverName, *peer;
@property (nonatomic, readonly) NSArray *activities;
@property (nonatomic, readonly) BOOL activated, dead, pairingInProgress, paired;
- (void)goodbye:(NSString *)reason;
- (void)abortPairing:(NSString *)reason thenClose:(BOOL)close;
- (void)didAdmit;
// From the UI (via the service, on the queue).
- (void)controller:(NSDictionary *)cmd;
- (void)sendPlayerState;
- (void)resendHello;
@end

@implementation SSSession {
    __weak SSService *_svc;
    SSWSConnection *_ws;
    dispatch_queue_t _q;
    SSPhase _phase;
    NSUInteger _gen;                      // bumps invalidate timers
    NSData *_clientInit, *_serverInit, *_serverKey;
    // Noise
    ss_handshake _hs;
    ss_cipher _rx, _tx;
    uint8_t _h[32];
    BOOL _transport, _rehsWaiting;
    NSString *_matched;                   // "lt" | "pr" | "sn"
    // activation
    NSArray *_activities;
    NSSet *_roles;
    BOOL _activated, _stateSent;
    // pairing
    NSUInteger _pairingIndex, _pairGen;
    NSData *_pendingLT;
    // fragmentation
    NSMutableData *_frag;
    int _fragType;
    BOOL _fragOn;
    // clock sync
    ss_time_filter _tf;
    int64_t _pendingT1, _burstStart;
    int _replies;
    BOOL _bestOK;
    int64_t _bestMeas, _bestErr, _bestT4;
    NSUInteger _bursts;
    // streams
    BOOL _playerStream, _artworkStream;
    NSArray *_artChannels;
    int _artCh;
    uint32_t _artTotal;
    int64_t _artTs;
    NSMutableData *_artBuf;
    NSUInteger _artGen[4], _metaGen, _colorGen;
    // ui
    NSString *_groupId;
}

- (instancetype)initWithSocket:(SSWSConnection *)ws service:(SSService *)svc {
    if ((self = [super init])) {
        _ws = ws; _svc = svc; _q = svc.q;
        _peer = ws.peer;
        _artCh = -1;
        _activities = @[]; _roles = [NSSet set];
        ss_tf_reset(&_tf);
    }
    return self;
}

- (BOOL)activated { return _activated; }
- (BOOL)dead { return _phase == SSPhaseDead; }
- (NSArray *)activities { return _activities; }
- (BOOL)pairingInProgress { return _pendingLT != nil; }
- (BOOL)paired { return [_matched isEqual:@"lt"]; }
- (BOOL)has:(NSString *)family { return [_roles containsObject:[family stringByAppendingString:@"@v1"]]; }
- (BOOL)playback { return [_activities containsObject:@"playback"]; }
- (BOOL)admitted { return [_svc isAdmitted:self]; }

- (void)begin {
    __weak SSSession *me = self;
    _ws.onMessage = ^(int op, NSData *data, int64_t arrival) { [me message:op data:data arrival:arrival]; };
    _ws.onClose = ^(NSString *reason) { [me closed:reason]; };
    _ws.onOpen = ^{ [me sendInit]; };
}

- (void)sendInit {
    if (_phase == SSPhaseDead) return;
    __weak SSSession *me = self;
    // client/init goes first, in the clear; its exact bytes start the prologue.
    NSDictionary *init = @{@"type": @"client/init", @"payload": @{
        @"client_id": [SSStore shared].clientId, @"version": @1, @"suite": @SS_NOISE_SUITE}};
    _clientInit = [NSJSONSerialization dataWithJSONObject:init options:0 error:nil];
    [_ws sendText:_clientInit];
    _phase = SSPhaseServerInit;
    [self deadline:30 phase:SSPhaseServerInit];
    [self deadline:30 phase:SSPhaseNoise1];
    // A connection that never declares its activities is dropped (Multiple servers).
    NSUInteger gen = _gen;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 45 * NSEC_PER_SEC), _q, ^{
        SSSession *s = me;
        if (s && gen == s->_gen && !s->_activated && s->_phase != SSPhaseDead) [s fail:@"no server/activate within 30 s"];
    });
}

- (void)deadline:(double)secs phase:(SSPhase)phase {
    __weak SSSession *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), _q, ^{
        SSSession *s = me;
        if (s && s->_phase == phase) [s fail:@"handshake timed out"];
    });
}

// Silent failure: close without another word.
- (void)fail:(NSString *)why {
    if (_phase == SSPhaseDead) return;
    SSLog(@"session %@: closing: %@", _serverName ?: _peer, why);
    [_ws close];
    [self closed:why];
}

- (void)closed:(NSString *)reason {
    if (_phase == SSPhaseDead) return;
    if (![reason isEqual:@"closed locally"]) SSLog(@"session %@: disconnected (%@)", _serverName ?: _peer, reason);
    // A server that hangs up on client/init most likely speaks the older, unencrypted
    // Sendspin (Music Assistant before 2.10.7). Say so, or the player just looks idle.
    if (_phase == SSPhaseServerInit && _clientInit && ![reason isEqual:@"closed locally"])
        [_svc issue:[NSString stringWithFormat:@"A server at %@ hung up before the encrypted handshake. If it's Music Assistant, "
                     @"update it to 2.10.7 or later; older versions speak an earlier Sendspin protocol.", _peer]];
    _phase = SSPhaseDead;
    _gen++;
    ss_hs_wipe(&_hs);
    ss_wipe(&_rx, sizeof(_rx)); ss_wipe(&_tx, sizeof(_tx));
    _ws.onMessage = nil; _ws.onClose = nil;
    [_svc sessionEnded:self];
}

// ---- sending ----
- (void)send:(NSString *)type payload:(NSDictionary *)payload {
    if (!_transport || _phase == SSPhaseDead) return;
    NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"type": type, @"payload": payload ?: @{}} options:0 error:nil];
    if (!json) return;
    if (SSDebugEnabled() && ![type isEqual:@"client/time"]) SSLog(@"-> %@ %@", type, [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]);
    NSMutableData *pt = [NSMutableData dataWithLength:1];
    [pt appendData:json];
    [self sendPlain:pt];
}

- (void)sendPlain:(NSData *)pt {
    // One Noise message carries at most 65535 - 16 bytes; bigger payloads are fragmented.
    if (pt.length <= SS_NOISE_MAX_MSG - 16) {
        NSMutableData *ct = [NSMutableData dataWithLength:pt.length + 16];
        ss_cipher_encrypt(&_tx, pt.bytes, pt.length, ct.mutableBytes);
        [_ws sendBinary:ct];
        return;
    }
    const uint8_t *b = pt.bytes;
    uint8_t type = b[0];
    NSUInteger at = 1, n = pt.length;
    BOOL first = YES;
    while (at < n) {
        NSUInteger room = SS_NOISE_MAX_MSG - 16 - (first ? 3 : 2);
        NSUInteger take = MIN(room, n - at);
        BOOL last = at + take >= n;
        NSMutableData *f = [NSMutableData data];
        uint8_t hdr[3] = {1, (uint8_t)((first ? 2 : 0) | (last ? 1 : 0)), type};
        [f appendBytes:hdr length:first ? 3 : 2];
        [f appendBytes:b + at length:take];
        NSMutableData *ct = [NSMutableData dataWithLength:f.length + 16];
        ss_cipher_encrypt(&_tx, f.bytes, f.length, ct.mutableBytes);
        [_ws sendBinary:ct];
        at += take; first = NO;
    }
}

- (void)goodbye:(NSString *)reason {
    if (_phase == SSPhaseDead) return;
    SSLog(@"session %@: goodbye (%@)", _serverName ?: _peer, reason);
    [self send:@"client/goodbye" payload:@{@"reason": reason}];
    [_ws close];
    [self closed:@"closed locally"];
}

- (void)abortPairing:(NSString *)reason thenClose:(BOOL)close {
    _pendingLT = nil;
    _pairGen++;
    [self send:@"pair/abort" payload:@{@"reason": reason}];
    if (close) { [_ws close]; [self closed:@"closed locally"]; }
    [self pairingUI:nil];
}

// ---- receiving ----
- (void)message:(int)op data:(NSData *)data arrival:(int64_t)arrival {
    if (_phase == SSPhaseDead) return;
    @try {
        if (!_transport) [self cleartext:op data:data];
        else [self encrypted:op data:data arrival:arrival];
    } @catch (NSException *e) {
        SSLog(@"session: exception %@ %@", e, e.callStackSymbols);
        [self fail:@"internal error"];
    }
}

- (NSDictionary *)parseJSON:(NSData *)data {
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]] || ![obj[@"type"] isKindOfClass:[NSString class]] ||
        ![obj[@"payload"] isKindOfClass:[NSDictionary class]]) return nil;
    return obj;
}

- (void)cleartext:(int)op data:(NSData *)data {
    NSDictionary *m = op == 1 ? [self parseJSON:data] : nil;
    if (!m) { [self fail:@"bad handshake message"]; return; }
    NSString *type = m[@"type"];
    NSDictionary *p = m[@"payload"];
    if (_phase == SSPhaseServerInit && ([type isEqual:@"server/hello"] || [type isEqual:@"server/time"])) {
        [_svc issue:[NSString stringWithFormat:@"The server at %@ uses the older, unencrypted Sendspin protocol. "
                     @"Update it (Music Assistant 2.10.7 or later) to play here.", _peer]];
        [self fail:@"server speaks the pre-encryption protocol"];
        return;
    }
    if (_phase == SSPhaseServerInit) {
        if ([type isEqual:@"server/error"]) { SSLog(@"session %@: server refused: %@", _peer, p[@"reason"]); [self fail:@"server/error"]; return; }
        if (![type isEqual:@"server/init"] || ![p[@"version"] isEqual:@1] || !SSIsB64url43(p[@"server_id"])) {
            [self fail:@"bad server/init"];
            return;
        }
        _serverInit = data;
        _serverId = [p[@"server_id"] copy];
        _serverKey = [SSStore unb64url:_serverId];
        _phase = SSPhaseNoise1;
        return;
    }
    if (_phase == SSPhaseNoise1 && [type isEqual:@"noise/handshake"]) {
        NSMutableData *prologue = [_clientInit mutableCopy];
        [prologue appendData:_serverInit];
        SSStore *st = [SSStore shared];
        ss_hs_init(&_hs, prologue.bytes, prologue.length, st.identityPrivate.bytes, st.identityPublic.bytes, _serverKey.bytes);
        NSData *reply = [self handshake:&_hs data:p[@"data"] rehandshake:NO];
        if (!reply) return;
        [_ws sendText:[NSJSONSerialization dataWithJSONObject:@{@"type": @"noise/handshake", @"payload": @{@"data": [SSStore b64url:reply]}} options:0 error:nil]];
        ss_hs_split(&_hs, &_rx, &_tx, _h);
        ss_hs_wipe(&_hs);
        _transport = YES;
        _phase = SSPhaseHello;
        SSLog(@"session %@: encrypted (%@)", _peer, _matched);
        [self deadline:30 phase:SSPhaseHello];
        return;
    }
    [self fail:[@"unexpected " stringByAppendingString:type]];
}

// Processes Noise message 1 and returns message 2, or nil after failing the session.
- (NSData *)handshake:(ss_handshake *)hs data:(id)b64 rehandshake:(BOOL)re {
    NSData *msg1 = [b64 isKindOfClass:[NSString class]] ? [SSStore unb64url:b64] : nil;
    uint8_t payload[512];
    size_t plen = 0;
    if (!msg1 || ss_hs_read1(hs, msg1.bytes, msg1.length, payload, sizeof(payload), &plen) != 0) {
        [self fail:@"Noise message 1 failed"];
        return nil;
    }
    id inner = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:payload length:plen] options:0 error:nil];
    NSString *cat = [inner isKindOfClass:[NSDictionary class]] ? inner[@"psk_category"] : nil;
    NSData *pskId = [inner isKindOfClass:[NSDictionary class]] && SSIsB64url43(inner[@"psk_id"]) ? [SSStore unb64url:inner[@"psk_id"]] : nil;
    if (!pskId || ![cat isKindOfClass:[NSString class]] || !([cat isEqual:@"lt"] || [cat isEqual:@"pr"] || [cat isEqual:@"sn"])) {
        [self fail:@"malformed Noise payload"];
        return nil;
    }
    // Find the PSK the server referenced, among candidates of the declared category.
    SSStore *st = [SSStore shared];
    NSData *psk = nil;
    uint8_t id_[32];
    if ([cat isEqual:@"sn"]) {
        ss_psk_id(id_, SS_SENTINEL_PSK);
        if (ss_ct_equal(id_, pskId.bytes, 32)) psk = [NSData dataWithBytes:SS_SENTINEL_PSK length:32];
    } else if ([cat isEqual:@"pr"]) {
        ss_psk_id(id_, st.pairingPSK.bytes);
        if (ss_ct_equal(id_, pskId.bytes, 32)) psk = st.pairingPSK;
    } else {
        SSPairingRecord *r = [st recordForPskId:pskId];
        if (r) {
            // A matched long-term PSK must belong to this server, or it's a misbinding.
            if (![r.serverId isEqual:_serverId]) { [self fail:@"pairing record belongs to another server"]; return nil; }
            psk = r.psk;
        }
    }
    NSString *matched = cat;
    if (!psk) {
        if (re) { [self fail:@"unknown PSK in re-handshake"]; return nil; }
        // Sentinel fallback: an authenticated "I can't use that credential" for the server.
        SSLog(@"session %@: server referenced a %@ PSK we don't hold; falling back to the Sentinel", _peer, cat);
        psk = [NSData dataWithBytes:SS_SENTINEL_PSK length:32];
        matched = @"sn";
    }
    uint8_t out[32 + 2 + 16];
    long n = ss_hs_write2(hs, psk.bytes, (const uint8_t *)"{}", 2, out, NULL);
    if (n < 0) { [self fail:@"Noise message 2 failed"]; return nil; }
    _matched = matched;
    return [NSData dataWithBytes:out length:(NSUInteger)n];
}

- (void)encrypted:(int)op data:(NSData *)data arrival:(int64_t)arrival {
    if (op != 2 || data.length < 16) { [self fail:@"cleartext after the handshake"]; return; }
    NSMutableData *pt = [NSMutableData dataWithLength:data.length - 16];
    if (ss_cipher_decrypt(&_rx, data.bytes, data.length, pt.mutableBytes) != 0) { [self fail:@"decryption failed"]; return; }
    if (!pt.length) { [self fail:@"empty message"]; return; }
    const uint8_t *b = pt.bytes;
    if (b[0] == 1) { [self fragment:pt arrival:arrival]; return; }
    if (_fragOn) { [self fail:@"message inside a fragmented message"]; return; }
    [self dispatch:b[0] body:b + 1 length:pt.length - 1 arrival:arrival];
}

- (void)fragment:(NSData *)pt arrival:(int64_t)arrival {
    const uint8_t *b = pt.bytes;
    if (pt.length < 2 || (b[1] & 0xfc)) { [self fail:@"bad fragment"]; return; }
    BOOL first = (b[1] & 2) != 0, last = (b[1] & 1) != 0;
    if (first) {
        if (_fragOn || pt.length < 3 || b[2] == 1) { [self fail:@"bad first fragment"]; return; }
        _fragOn = YES; _fragType = b[2];
        _frag = [NSMutableData dataWithBytes:b + 3 length:pt.length - 3];
    } else {
        if (!_fragOn) { [self fail:@"stray fragment"]; return; }
        [_frag appendBytes:b + 2 length:pt.length - 2];
    }
    if (_frag.length > 16 * 1024 * 1024) { [self fail:@"fragmented message too large"]; return; }
    if (last) {
        NSData *whole = _frag;
        int type = _fragType;
        _fragOn = NO; _frag = nil;
        [self dispatch:type body:whole.bytes length:whole.length arrival:arrival];
    }
}

- (void)dispatch:(int)type body:(const uint8_t *)body length:(NSUInteger)len arrival:(int64_t)arrival {
    if (type == 0) {
        NSDictionary *m = [self parseJSON:[NSData dataWithBytes:body length:len]];
        if (!m) { [self fail:@"bad JSON message"]; return; }
        [self json:m[@"type"] payload:m[@"payload"] arrival:arrival];
        return;
    }
    if (!_activated) return;
    if (type == 4) {
        if (len < 12) { [self fail:@"short audio chunk"]; return; }
        if (![self has:@"player"]) return;
        if (!_playerStream || ![self playback] || ![self admitted]) return;
        int64_t ts = SSBE64(body);
        // body + 8: send_ahead, used only for delay statistics
        [[SSAudio shared] enqueuePCM:body + 12 bytes:len - 12 timestamp:ts];
        return;
    }
    if (type >= 8 && type <= 11) { if ([self has:@"artwork"]) [self artwork:type - 8 body:body length:len]; return; }
    // Anything else (visualizer, unknown) is ignored.
}

- (void)json:(NSString *)type payload:(NSDictionary *)p arrival:(int64_t)arrival {
    if (SSDebugEnabled() && ![type isEqual:@"server/time"]) {
        NSData *j = [NSJSONSerialization dataWithJSONObject:p options:0 error:nil];
        SSLog(@"<- %@ %@", type, j ? [[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding] : p);
    }
    if (_phase == SSPhaseHello) {
        if (![type isEqual:@"server/hello"]) return;
        _serverName = [p[@"name"] isKindOfClass:[NSString class]] ? SSTruncUTF8(p[@"name"], 64) : @"Sendspin server";
        [self sendHello];
        _phase = SSPhaseActivate;
        return;
    }
    if ([type isEqual:@"server/activate"]) { [self activate:p]; return; }
    if ([type isEqual:@"noise/handshake"]) { [self rehandshake:p]; return; }
    if (!_activated) return;            // nothing else is valid before the first activation
    if ([type isEqual:@"server/time"]) [self serverTime:p arrival:arrival];
    else if ([type isEqual:@"stream/start"]) [self streamStart:p];
    else if ([type isEqual:@"stream/clear"]) [self streamClear:p];
    else if ([type isEqual:@"stream/end"]) [self streamEnd:p];
    else if ([type isEqual:@"server/state"]) [self serverState:p];
    else if ([type isEqual:@"server/command"]) [self serverCommand:p];
    else if ([type isEqual:@"group/update"]) [self groupUpdate:p];
    else if ([type isEqual:@"server/unpair"]) [self unpair];
    else if ([type isEqual:@"server/pair-finalize"]) [self pairFinalized];
    else if ([type isEqual:@"pair/abort"]) {
        SSLog(@"session %@: server aborted pairing (%@)", _serverName, p[@"reason"]);
        _pendingLT = nil; _pairGen++;
        [self pairingUI:[NSString stringWithFormat:@"Pairing with %@ was cancelled.", _serverName]];
    } else if ([type hasPrefix:@"server/pair-"]) {
        [self fail:@"pairing message for a method this player doesn't offer"];
    }
}

// ---- hello / activate ----
- (NSDictionary *)helloPayload {
    SSStore *st = [SSStore shared];
    return @{
        @"name": SSTruncUTF8(st.playerName, 64),
        @"device_info": @{@"product_name": @"Apple TV", @"manufacturer": @"Apple", @"software_version": @"SendspinTV " SS_VERSION},
        @"supported_roles": @[@"player@v1", @"controller@v1", @"metadata@v1", @"artwork@v1", @"color@v1"],
        @"player@v1_support": @{
            @"supported_formats": @[@{@"codec": @"pcm", @"channels": @SS_CHANNELS, @"sample_rate": @SS_RATE, @"bit_depth": @16}],
            @"buffer_capacity": @SS_BUFFER_CAPACITY,
        },
        @"supported_pair_methods": @{@"pairing_psk": @{@"locations": @[@"device"]}},
        @"unpaired_access": @{@"enabled": @(st.unpairedAccess)},
    };
}

- (void)sendHello { [self send:@"client/hello" payload:[self helloPayload]]; }

// client/hello is sent once per connection; a changed name or unpaired-access setting
// reaches the server by reconnecting.
- (void)resendHello { [self goodbye:@"restart"]; }

- (void)activate:(NSDictionary *)p {
    if (_phase != SSPhaseActivate && _phase != SSPhaseActive) return;
    NSArray *acts = SSKnownActivities(p[@"activities"]);
    BOOL hasPlay = [acts containsObject:@"playback"], hasPair = [acts containsObject:@"pairing"];
    if (hasPair) _pairingIndex++;
    _rehsWaiting = NO;
    BOOL paired = [_matched isEqual:@"lt"];
    BOOL ua = [SSStore shared].unpairedAccess;
    // Which activity sets the matched PSK allows (server/activate table).
    BOOL allowed = paired ? !hasPair : (!hasPlay || ua);
    BOOL capable = paired ? !hasPair : ua;
    NSArray *rolesIn = [p[@"active_roles"] isKindOfClass:[NSArray class]] ? p[@"active_roles"] : nil;
    NSSet *roles = rolesIn ? [NSSet setWithArray:rolesIn] : (_activated ? _roles : [NSSet set]);
    if (!rolesIn && !capable) roles = [NSSet set];     // persisted roles lapse rather than fail
    BOOL ok = allowed && (!roles.count || capable);
    if (!ok && !paired && !ua) { [self goodbye:@"pairing_required"]; [self pairingUI:nil]; return; }
    if (!ok) { [self goodbye:@"unauthorized"]; return; }
    if (hasPair) {
        NSDictionary *pairing = [p[@"pairing"] isKindOfClass:[NSDictionary class]] ? p[@"pairing"] : @{};
        if (![pairing[@"method"] isEqual:@"pairing_psk"] || ![_matched isEqual:@"pr"]) {
            [self send:@"pair/abort" payload:@{@"reason": @"method_not_supported"}];
            return;
        }
    }
    // Admission: only one server at a time gets this player.
    if (![_svc arbitrate:self activities:acts]) {
        if (hasPair) [self abortPairing:@"concurrent_attempt" thenClose:YES];
        else [self goodbye:@"concurrent_attempt"];
        return;
    }
    BOOL first = !_activated;
    NSSet *old = _roles;
    BOOL hadPlay = [self playback];
    _activated = YES;
    _phase = SSPhaseActive;
    _activities = acts;
    _roles = roles;
    // Roles that went away take their streams and state with them.
    if ((![self has:@"player"] || !hasPlay) && _playerStream) [self endPlayer];
    if (![self has:@"artwork"] && _artworkStream) [self endArtwork];
    if (![self has:@"metadata"]) { _metaGen++; [_svc ui:^(SSNowState *st) { st.metadata = nil; }]; }
    if (![self has:@"color"]) { _colorGen++; [_svc ui:^(SSNowState *st) { st.colors = nil; }]; }
    if (![self has:@"controller"]) [_svc ui:^(SSNowState *st) { st.controller = nil; }];
    if (hasPlay) [SSStore shared].lastPlaybackServer = _serverId;
    if (!hasPair && _pendingLT) { _pendingLT = nil; _pairGen++; }
    if (paired) [[SSStore shared] touchRecord:_serverId name:_serverName];
    SSLog(@"session %@: activate %@ roles %@%@", _serverName, acts, [[roles allObjects] componentsJoinedByString:@","], first ? @" (first)" : @"");
    [self publishUI];
    if (first) [self startBurst];
    else if (_stateSent) {
        NSMutableSet *added = [roles mutableCopy];
        [added minusSet:old];
        if ([added containsObject:@"player@v1"] || [added containsObject:@"artwork@v1"]) [self sendState];
    }
    if (hasPlay && !hadPlay) SSLog(@"session %@: playback declared", _serverName);
    if (hasPair) [self startPairing];
}

- (void)didAdmit {
    ss_clock_publish([SSAudio clock], &_tf);
    [self publishUI];
}

- (void)publishUI {
    if (![self admitted]) return;
    NSString *name = _serverName, *sid = _serverId, *peer = _peer;
    NSArray *acts = _activities, *roles = [[_roles allObjects] sortedArrayUsingSelector:@selector(compare:)];
    BOOL paired = self.paired;
    [_svc ui:^(SSNowState *st) {
        st.connected = YES;
        st.serverName = name; st.serverId = sid; st.serverAddress = peer;
        st.activities = acts; st.activeRoles = roles;
        st.paired = paired;
        st.awaitingApproval = roles.count == 0 && acts.count == 0;
    }];
}

// ---- pairing (Pairing PSK method) ----
- (void)startPairing {
    uint8_t k[32];
    const uint8_t *ppsk = [SSStore shared].pairingPSK.bytes;
    do { ss_random(k, 32); } while (ss_ct_equal(k, SS_SENTINEL_PSK, 32) || ss_ct_equal(k, ppsk, 32));
    _pendingLT = [NSData dataWithBytes:k length:32];
    ss_wipe(k, 32);
    NSUInteger gen = ++_pairGen;
    [self send:@"client/pair-init" payload:@{@"pairing_index": @(_pairingIndex)}];
    [self send:@"client/pair-finalize" payload:@{@"long_term_psk": [SSStore b64url:_pendingLT]}];
    [self pairingUI:[NSString stringWithFormat:@"Pairing with %@…", _serverName]];
    __weak SSSession *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC), _q, ^{
        SSSession *s = me;
        if (s && gen == s->_pairGen && s->_pendingLT) [s abortPairing:@"attempt_timeout" thenClose:NO];
    });
}

- (void)pairFinalized {
    if (!_pendingLT) return;                 // stale: the attempt already ended
    [[SSStore shared] saveRecord:_serverId psk:_pendingLT name:_serverName keepingServer:_serverId];
    _pendingLT = nil;
    _pairGen++;
    SSLog(@"session %@: paired", _serverName);
    [self pairingUI:[NSString stringWithFormat:@"Paired with %@.", _serverName]];
}

- (void)pairingUI:(NSString *)text {
    [_svc ui:^(SSNowState *st) { st.pairingStatus = text; }];
}

- (void)unpair {
    if (![self paired]) return;              // only a paired session can unpair
    [[SSStore shared] removeRecord:_serverId];
    [self pairingUI:[NSString stringWithFormat:@"%@ unpaired this Apple TV.", _serverName]];
    [self goodbye:@"unpaired"];
}

// In-band re-handshake: the prologue is the previous handshake hash.
- (void)rehandshake:(NSDictionary *)p {
    if (_phase != SSPhaseActive && _phase != SSPhaseActivate) return;
    SSStore *st = [SSStore shared];
    ss_handshake hs;
    ss_hs_init(&hs, _h, 32, st.identityPrivate.bytes, st.identityPublic.bytes, _serverKey.bytes);
    _rehsWaiting = YES;                       // no new application messages until server/activate
    NSData *reply = [self handshake:&hs data:p[@"data"] rehandshake:YES];
    if (!reply) { ss_hs_wipe(&hs); return; }
    [self send:@"noise/handshake" payload:@{@"data": [SSStore b64url:reply]}];   // still under the old keys
    ss_hs_split(&hs, &_rx, &_tx, _h);
    ss_hs_wipe(&hs);
    _pairingIndex = 0;
    SSLog(@"session %@: re-keyed (%@)", _serverName, _matched);
    [self publishUI];
}

// ---- clock sync ----
- (void)startBurst {
    if (_phase == SSPhaseDead) return;
    _burstStart = ss_now_us();
    _replies = 0;
    _bestOK = NO;
    [self sendTime];
    // Bursts at least every 10 s; quicker at first so the filter settles.
    double every = _bursts < 5 ? 1.0 : 5.0;
    NSUInteger gen = _gen;
    __weak SSSession *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(every * NSEC_PER_SEC)), _q, ^{
        SSSession *s = me;
        if (s && gen == s->_gen) [s startBurst];
    });
}

- (void)sendTime {
    if (_rehsWaiting) {
        __weak SSSession *me = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), _q, ^{ [me sendTime]; });
        return;
    }
    int64_t t1 = ss_now_us();
    _pendingT1 = t1;
    [self send:@"client/time" payload:@{@"client_transmitted": @(t1)}];
    __weak SSSession *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), _q, ^{
        SSSession *s = me;
        if (s && s->_pendingT1 == t1) { s->_pendingT1 = 0; [s burstStep]; }   // no reply: carry on
    });
}

- (void)serverTime:(NSDictionary *)p arrival:(int64_t)t4 {
    int64_t t1 = [p[@"client_transmitted"] longLongValue];
    if (!t1 || t1 != _pendingT1) return;
    _pendingT1 = 0;
    int64_t meas, err;
    ss_tf_measure(t1, [p[@"server_received"] longLongValue], [p[@"server_transmitted"] longLongValue], t4, &meas, &err);
    if (err > 0 && (!_bestOK || err < _bestErr)) { _bestOK = YES; _bestMeas = meas; _bestErr = err; _bestT4 = t4; }
    [self burstStep];
}

- (void)burstStep {
    if (++_replies < 8) { [self sendTime]; return; }
    _bursts++;
    if (_bestOK && ss_tf_update(&_tf, _bestMeas, _bestErr, _bestT4) && [self admitted])
        ss_clock_publish([SSAudio clock], &_tf);
    if (!_stateSent && _tf.count >= 1) [self sendState];
}

// ---- client/state ----
- (NSDictionary *)playerObject {
    SSStore *st = [SSStore shared];
    return @{@"volume": @(st.volume), @"muted": @(st.muted), @"output_delay_ms": @(st.outputDelayMs),
             @"required_lead_time_ms": @SS_LEAD_MS, @"min_buffer_ms": @SS_MIN_BUFFER_MS,
             @"supported_commands": @[@"volume", @"mute", @"set_output_delay"]};
}

- (void)sendState {
    if (_rehsWaiting || _phase != SSPhaseActive) return;
    NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:@YES forKey:@"available"];
    if ([self has:@"player"]) p[@"player"] = [self playerObject];
    if ([self has:@"artwork"])
        p[@"artwork"] = @{@"channels": @[@{@"source": @"album", @"format": @"jpeg", @"width": @SS_ART_PX, @"height": @SS_ART_PX}]};
    _stateSent = YES;
    [self send:@"client/state" payload:p];
}

- (void)sendPlayerState {
    if (!_stateSent || ![self has:@"player"]) return;
    [self send:@"client/state" payload:@{@"available": @YES, @"player": [self playerObject]}];
}

// ---- streams ----
- (void)streamStart:(NSDictionary *)p {
    NSDictionary *pl = [p[@"player"] isKindOfClass:[NSDictionary class]] ? p[@"player"] : nil;
    if (pl && [self has:@"player"] && [self playback]) {
        if (![pl[@"codec"] isEqual:@"pcm"] || [pl[@"sample_rate"] intValue] != SS_RATE ||
            [pl[@"channels"] intValue] != SS_CHANNELS || [pl[@"bit_depth"] intValue] != 16) {
            [self fail:@"server picked a format this player didn't offer"];
            return;
        }
        BOOL fresh = !_playerStream;
        _playerStream = YES;
        if ([self admitted]) {
            SSAudio *a = [SSAudio shared];
            if ([a startWithSampleRate:SS_RATE channels:SS_CHANNELS] && fresh) [a clear];
        }
        SSLog(@"session %@: player stream %@", _serverName, fresh ? @"started" : @"updated");
        NSString *fmt = @"PCM · 48 kHz · 16-bit · stereo";
        [_svc ui:^(SSNowState *st) {
            st.streaming = YES;
            st.formatText = fmt;
            if (fresh) [[NSNotificationCenter defaultCenter] postNotificationName:SSPlaybackArrived object:st];
        }];
    }
    NSDictionary *aw = [p[@"artwork"] isKindOfClass:[NSDictionary class]] ? p[@"artwork"] : nil;
    if (aw && [self has:@"artwork"]) {
        NSArray *ch = [aw[@"channels"] isKindOfClass:[NSArray class]] ? aw[@"channels"] : @[];
        if (![ch isEqual:_artChannels]) {
            for (int i = 0; i < 4; i++) _artGen[i]++;       // a new configuration discards pending images
            if (_artCh >= 0) { _artCh = -1; _artBuf = nil; }
        }
        _artChannels = ch;
        _artworkStream = YES;
    }
}

- (NSArray *)rolesIn:(NSDictionary *)p defaults:(NSArray *)d {
    NSArray *r = p[@"roles"];
    return [r isKindOfClass:[NSArray class]] && r.count ? r : d;
}

- (void)streamClear:(NSDictionary *)p {
    NSArray *roles = [self rolesIn:p defaults:@[@"player", @"visualizer"]];
    if (![roles containsObject:@"player"] || !_playerStream || ![self admitted]) return;
    id from = p[@"from_timestamp"];
    if ([from isKindOfClass:[NSNumber class]]) [[SSAudio shared] clearFrom:[from longLongValue]];
    else [[SSAudio shared] clear];
}

- (void)streamEnd:(NSDictionary *)p {
    NSArray *roles = [self rolesIn:p defaults:@[@"player", @"artwork", @"visualizer"]];
    if ([roles containsObject:@"player"] && _playerStream) [self endPlayer];
    if ([roles containsObject:@"artwork"] && _artworkStream) [self endArtwork];
}

- (void)endPlayer {
    _playerStream = NO;
    if ([self admitted]) {
        [[SSAudio shared] clear];
        [[SSAudio shared] stopSoon];
    }
    SSLog(@"session %@: player stream ended", _serverName);
    [_svc ui:^(SSNowState *st) { st.streaming = NO; }];
}

- (void)endArtwork {
    _artworkStream = NO;
    for (int i = 0; i < 4; i++) _artGen[i]++;
    _artCh = -1; _artBuf = nil;
    [_svc ui:^(SSNowState *st) { st.artwork = nil; st.artworkGeneration++; }];
}

// Artwork binary: announce / parts / cancel (Artwork messages).
- (void)artwork:(int)ch body:(const uint8_t *)b length:(NSUInteger)len {
    if (len < 1 || len > 65518) { [self fail:@"bad artwork message"]; return; }
    uint8_t flags = b[0];
    if ((flags & 0xfc) || (flags & 3) == 3) { [self fail:@"bad artwork flags"]; return; }
    if (!_artworkStream) return;
    if (flags & 1) {                                     // cancel
        if (len != 1) { [self fail:@"bad artwork cancel"]; return; }
        _artGen[ch]++;
        if (_artCh == ch) { _artCh = -1; _artBuf = nil; }
        return;
    }
    if (flags & 2) {                                     // announce
        if (len != 13) { [self fail:@"bad artwork announce"]; return; }
        if (_artCh >= 0) { [self fail:@"artwork announce during a transfer"]; return; }
        _artGen[ch]++;                                   // replaces the channel's pending image
        _artTs = SSBE64(b + 1);
        _artTotal = SSBE32(b + 9);
        if (_artTotal == 0) { [self showArtwork:nil channel:ch at:_artTs]; return; }
        if (_artTotal > 8 * 1024 * 1024) { _artCh = -2; return; }   // too large: count but don't keep
        _artCh = ch;
        _artBuf = [NSMutableData dataWithCapacity:_artTotal];
        return;
    }
    if (_artCh != ch) { [self fail:@"artwork part out of sequence"]; return; }
    if (_artBuf.length + (len - 1) > _artTotal) { [self fail:@"artwork part past total_size"]; return; }
    [_artBuf appendBytes:b + 1 length:len - 1];
    if (_artBuf.length == _artTotal) {
        NSData *img = _artBuf;
        _artCh = -1; _artBuf = nil;
        [self showArtwork:img channel:ch at:_artTs];
    }
}

- (void)showArtwork:(NSData *)img channel:(int)ch at:(int64_t)serverTs {
    if (ch != 0) return;
    NSUInteger gen = _artGen[ch];
    __weak SSSession *me = self;
    [self atServerTime:serverTs run:^{
        SSSession *s = me;
        if (!s || s->_artGen[ch] != gen || ![s admitted]) return;
        [s->_svc ui:^(SSNowState *st) { st.artwork = img; st.artworkGeneration++; }];
    }];
}

// Runs `block` on the queue once the server clock reaches `serverTs` (now, if it has).
- (void)atServerTime:(int64_t)serverTs run:(dispatch_block_t)block {
    double wait = 0;
    if (_tf.count) {
        ss_clock_snapshot s = {_tf.offset, _tf.use_drift ? _tf.drift : 0, _tf.last_update, _tf.count, 0};
        wait = (double)(ss_client_time(&s, serverTs) - ss_now_us()) / 1e6;
    }
    if (wait <= 0.005) block();
    else dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MIN(wait, 30) * NSEC_PER_SEC)), _q, block);
}

// ---- state / commands ----
- (void)serverState:(NSDictionary *)p {
    if (![self admitted]) return;
    NSDictionary *md = [p[@"metadata"] isKindOfClass:[NSDictionary class]] ? p[@"metadata"] : nil;
    if (md && [self has:@"metadata"]) {
        NSUInteger gen = ++_metaGen;            // replaces any pending update
        __weak SSSession *me = self;
        [self atServerTime:[md[@"timestamp"] longLongValue] run:^{
            SSSession *s = me;
            if (!s || s->_metaGen != gen) return;
            [s->_svc ui:^(SSNowState *st) { st.metadata = md; }];
        }];
    }
    NSDictionary *color = [p[@"color"] isKindOfClass:[NSDictionary class]] ? p[@"color"] : nil;
    if (color && [self has:@"color"]) {
        NSUInteger gen = ++_colorGen;
        __weak SSSession *me = self;
        [self atServerTime:[color[@"timestamp"] longLongValue] run:^{
            SSSession *s = me;
            if (!s || s->_colorGen != gen) return;
            [s->_svc ui:^(SSNowState *st) { st.colors = color; }];
        }];
    }
    NSDictionary *ctl = [p[@"controller"] isKindOfClass:[NSDictionary class]] ? p[@"controller"] : nil;
    if (ctl && [self has:@"controller"]) [_svc ui:^(SSNowState *st) { st.controller = ctl; }];
}

- (void)serverCommand:(NSDictionary *)p {
    NSDictionary *pl = [p[@"player"] isKindOfClass:[NSDictionary class]] ? p[@"player"] : nil;
    if (!pl || ![self has:@"player"]) return;
    NSString *cmd = pl[@"command"];
    SSStore *st = [SSStore shared];
    if ([cmd isEqual:@"volume"] && [pl[@"volume"] isKindOfClass:[NSNumber class]]) st.volume = [pl[@"volume"] integerValue];
    else if ([cmd isEqual:@"mute"] && [pl[@"mute"] isKindOfClass:[NSNumber class]]) st.muted = [pl[@"mute"] boolValue];
    else if ([cmd isEqual:@"set_output_delay"] && [pl[@"output_delay_ms"] isKindOfClass:[NSNumber class]]) st.outputDelayMs = [pl[@"output_delay_ms"] integerValue];
    else return;
    [[SSAudio shared] setVolume:st.volume muted:st.muted];
    [[SSAudio shared] setOutputDelayMs:st.outputDelayMs];
    [self sendPlayerState];
}

- (void)groupUpdate:(NSDictionary *)p {
    // The current spec makes group_id 43 base64url characters and says to close on anything
    // else, but servers on aiosendspin 10.x (Music Assistant 2.10.7-2.10.13) send UUIDs.
    // Any sane identifier is accepted so those keep working.
    id gidValue = p[@"group_id"];
    if (![gidValue isKindOfClass:[NSString class]] || ![gidValue length] || [gidValue length] > 128) {
        [self fail:@"malformed group_id"];
        return;
    }
    if (![self admitted]) return;
    NSString *state = [p[@"playback_state"] isKindOfClass:[NSString class]] ? p[@"playback_state"] : @"stopped";
    NSString *name = [p[@"group_name"] isKindOfClass:[NSString class]] ? p[@"group_name"] : @"";
    NSString *gid = p[@"group_id"];
    _groupId = gid;
    [_svc ui:^(SSNowState *st) { st.playbackState = state; st.groupName = name; st.groupId = gid; }];
}

- (void)controller:(NSDictionary *)cmd {
    if (![self has:@"controller"] || _rehsWaiting || _phase != SSPhaseActive) return;
    [self send:@"client/command" payload:@{@"controller": cmd}];
}

@end

// ---- service ----------------------------------------------------------------------
@interface SSService () <NSNetServiceDelegate>
@end

@implementation SSService {
    dispatch_queue_t _q;
    SSWSListener *_listener;
    NSMutableArray *_sessions;          // queue
    SSSession *_admitted;               // queue
    NSNetService *_net;                 // main
    BOOL _uiPosted;
}

+ (SSService *)shared {
    static SSService *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[SSService alloc] init]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _q = dispatch_queue_create("ss.net", DISPATCH_QUEUE_SERIAL);
        _sessions = [NSMutableArray array];
        _state = [[SSNowState alloc] init];
        [SSAudio shared].controlQueue = _q;
    }
    return self;
}

- (dispatch_queue_t)q { return _q; }

- (void)ui:(void (^)(SSNowState *))block {
    dispatch_async(dispatch_get_main_queue(), ^{
        block(self->_state);
        if (self->_uiPosted) return;            // coalesce bursts of changes into one notification
        self->_uiPosted = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_uiPosted = NO;
            [[NSNotificationCenter defaultCenter] postNotificationName:SSStateChanged object:self->_state];
        });
    });
}

// ---- lifecycle (main) ----
- (void)start {
    if (_started) return;
    _started = YES;
    SSStore *st = [SSStore shared];
    [[SSAudio shared] setVolume:st.volume muted:st.muted];
    [[SSAudio shared] setOutputDelayMs:st.outputDelayMs];
    dispatch_async(_q, ^{
        if (!self->_listener) {
            self->_listener = [[SSWSListener alloc] initWithPort:SS_PORT path:SS_PATH queue:self->_q];
            __weak SSService *me = self;
            self->_listener.onConnection = ^(SSWSConnection *c) { [me accepted:c]; };
        }
        NSError *err = nil;
        BOOL ok = [self->_listener start:&err];
        uint16_t port = self->_listener.port;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!ok) {
                SSLog(@"service: could not listen: %@", err);
                [self ui:^(SSNowState *s) { s.serviceError = @"Couldn't open a network port."; s.advertising = NO; }];
                return;
            }
            [self advertise:port];
        });
    });
}

- (void)advertise:(uint16_t)port {
    [_net stop];
    NSString *name = [SSStore shared].playerName;
    _net = [[NSNetService alloc] initWithDomain:@"local." type:@"_sendspin._tcp." name:name port:port];
    [_net setTXTRecordData:[NSNetService dataFromTXTRecordDictionary:@{
        @"path": [SS_PATH dataUsingEncoding:NSUTF8StringEncoding],
        @"name": [SSTruncUTF8(name, 64) dataUsingEncoding:NSUTF8StringEncoding]}]];
    _net.delegate = self;
    [_net scheduleInRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    [_net publish];
    SSLog(@"service: advertising “%@” on port %u", name, port);
    [self ui:^(SSNowState *s) { s.advertising = YES; s.port = port; s.serviceError = nil; }];
}

- (void)netServiceDidPublish:(NSNetService *)sender { SSLog(@"service: mDNS published as “%@”", sender.name); }

- (void)netService:(NSNetService *)sender didNotPublish:(NSDictionary *)errorDict {
    SSLog(@"service: mDNS publish failed: %@", errorDict);
    [self ui:^(SSNowState *s) { s.serviceError = @"Couldn't announce this player on the network."; }];
}

- (void)stop {
    if (!_started) return;
    _started = NO;
    [_net stop];
    _net = nil;
    dispatch_async(_q, ^{
        for (SSSession *s in [self->_sessions copy]) [s goodbye:@"user_request"];
        [self->_listener stop];
        [[SSAudio shared] stopNow];
    });
    [self ui:^(SSNowState *s) { s.advertising = NO; s.connected = NO; }];
}

- (void)restart {
    if (!_started) { [self start]; return; }
    dispatch_async(_q, ^{
        // Tell servers to come back: they reconnect and read the new client/hello.
        for (SSSession *s in [self->_sessions copy]) [s resendHello];
        uint16_t port = self->_listener.port;
        dispatch_async(dispatch_get_main_queue(), ^{ [self advertise:port]; });
    });
}

// ---- connections (queue) ----
- (void)accepted:(SSWSConnection *)c {
    NSUInteger provisional = 0;
    for (SSSession *s in _sessions) if (!s.activated) provisional++;
    if (provisional >= SS_MAX_PROVISIONAL) { SSLog(@"service: too many pending connections; refusing %@", c.peer); [c close]; return; }
    SSSession *s = [[SSSession alloc] initWithSocket:c service:self];
    [_sessions addObject:s];
    [s begin];                              // client/init follows the upgrade reply
}

- (BOOL)isAdmitted:(SSSession *)s { return s != nil && s == _admitted; }

- (void)issue:(NSString *)text {
    SSLog(@"service: %@", text);
    [self ui:^(SSNowState *st) { st.lastIssue = text; }];
}

// Multiple servers (server-initiated), with a cap of one admitted connection.
- (BOOL)arbitrate:(SSSession *)s activities:(NSArray *)acts {
    if (s == _admitted) return YES;
    SSSession *a = _admitted;
    if (a && a.dead) a = _admitted = nil;
    BOOL win = YES;
    if (a) {
        if ([a.serverId isEqual:s.serverId]) win = YES;              // the same server came back; the old link is stale
        else if (a.pairingInProgress) win = NO;
        else {
            int rs = SSRank(acts), ra = SSRank(a.activities);
            if (rs == 0 && ra == 0) {
                NSString *last = [SSStore shared].lastPlaybackServer;
                win = [s.serverId isEqual:last] && ![a.serverId isEqual:last];
            } else {
                win = rs >= ra;
            }
        }
        if (!win) { SSLog(@"service: refusing %@; %@ keeps this player", s.serverName, a.serverName); return NO; }
        SSLog(@"service: %@ takes over from %@", s.serverName, a.serverName);
        _admitted = nil;
        if (a.pairingInProgress) [a abortPairing:@"concurrent_attempt" thenClose:YES];
        else [a goodbye:@"another_server"];
    }
    _admitted = s;
    [self ui:^(SSNowState *st) { st.lastIssue = nil; }];
    [[SSAudio shared] stopNow];
    ss_clock_clear([SSAudio clock]);
    [s didAdmit];
    [self ui:^(SSNowState *st) {
        st.metadata = nil; st.artwork = nil; st.artworkGeneration++; st.colors = nil; st.controller = nil;
        st.groupName = nil; st.groupId = nil; st.playbackState = nil; st.streaming = NO;
    }];
    return YES;
}

- (void)sessionEnded:(SSSession *)s {
    [_sessions removeObject:s];
    if (s != _admitted) return;
    _admitted = nil;
    [[SSAudio shared] stopNow];
    ss_clock_clear([SSAudio clock]);
    [self ui:^(SSNowState *st) {
        st.connected = NO; st.streaming = NO; st.playbackState = nil; st.metadata = nil; st.artwork = nil;
        st.artworkGeneration++; st.colors = nil; st.controller = nil; st.groupName = nil; st.activities = nil;
        st.activeRoles = nil; st.awaitingApproval = NO; st.paired = NO;
    }];
}

// ---- UI entry points (main) ----
- (void)withAdmitted:(void (^)(SSSession *s))block {
    dispatch_async(_q, ^{ if (self->_admitted && !self->_admitted.dead) block(self->_admitted); });
}

- (void)command:(NSString *)cmd {
    if (![_state canCommand:cmd]) return;
    [self withAdmitted:^(SSSession *s) { [s controller:@{@"command": cmd}]; }];
}

- (void)seekRelativeMs:(NSInteger)offset {
    if (![_state canCommand:@"seek_relative"]) return;
    [self withAdmitted:^(SSSession *s) { [s controller:@{@"command": @"seek_relative", @"offset_ms": @(offset)}]; }];
}

- (void)seekToMs:(NSInteger)position {
    if (![_state canCommand:@"seek"]) return;
    NSInteger maxMs = [_state.controller[@"seek_max_ms"] integerValue];
    position = MAX(0, MIN(position, maxMs));
    [self withAdmitted:^(SSSession *s) { [s controller:@{@"command": @"seek", @"position_ms": @(position)}]; }];
}

- (void)applyPlayerSettings {
    SSStore *st = [SSStore shared];
    [[SSAudio shared] setVolume:st.volume muted:st.muted];
    [[SSAudio shared] setOutputDelayMs:st.outputDelayMs];
    [self withAdmitted:^(SSSession *s) { [s sendPlayerState]; }];
}

- (void)setPlayerVolume:(NSInteger)volume { [SSStore shared].volume = volume; [self applyPlayerSettings]; }
- (void)setPlayerMuted:(BOOL)muted { [SSStore shared].muted = muted; [self applyPlayerSettings]; }
- (void)setOutputDelayMs:(NSInteger)ms { [SSStore shared].outputDelayMs = ms; [self applyPlayerSettings]; }

- (void)setUnpairedAccess:(BOOL)on {
    [SSStore shared].unpairedAccess = on;
    dispatch_async(_q, ^{
        // Turning it off ends connections that rely on it; either way the servers reconnect
        // and see the new setting in client/hello.
        for (SSSession *s in [self->_sessions copy]) {
            if (!on && !s.paired) [s goodbye:@"pairing_required"];
            else [s resendHello];
        }
    });
}

- (void)forgetServer:(NSString *)serverId {
    [[SSStore shared] removeRecord:serverId];
    dispatch_async(_q, ^{
        for (SSSession *s in [self->_sessions copy])
            if ([s.serverId isEqual:serverId] && s.paired) [s goodbye:@"user_request"];
    });
}

- (NSString *)debugSummary {
    SSAudioStats a = [[SSAudio shared] stats];
    ss_clock_snapshot c;
    ss_clock_read([SSAudio clock], &c);
    return [NSString stringWithFormat:@"sync ±%.0f µs (%d samples) · buffer %u ms · error %lld µs · %u snaps, %u drops, %u repeats, %u underruns",
            c.count ? c.error_us : -1.0, c.count, a.bufferedMs, a.lastErrorUs, a.snaps, a.drops, a.dups, a.underruns];
}

@end
