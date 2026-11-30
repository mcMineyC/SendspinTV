// See SSWebSocket.h.

#import "SSWebSocket.h"
#import "SSLog.h"
#include "SSTimeFilter.h"

#include <CommonCrypto/CommonDigest.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <unistd.h>

#define SS_WS_MAX_MESSAGE (8u * 1024 * 1024)
#define SS_WS_MAX_HEADER 16384
#define SS_WS_PING_EVERY 20.0
#define SS_WS_DEAD_AFTER 75.0

static void SSNonBlocking(int fd) {
    int fl = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, fl | O_NONBLOCK);
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));   // a SIGPIPE would kill the whole UI process
}

@interface SSWSConnection ()
- (instancetype)initWithFD:(int)fd peer:(NSString *)peer path:(NSString *)path queue:(dispatch_queue_t)q;
- (void)start;
@end

// ---- listener ---------------------------------------------------------------------
@implementation SSWSListener {
    uint16_t _wantPort;
    NSString *_path;
    dispatch_queue_t _q;
    int _fd;
    dispatch_source_t _src;
}

- (instancetype)initWithPort:(uint16_t)port path:(NSString *)path queue:(dispatch_queue_t)queue {
    if ((self = [super init])) { _wantPort = port; _path = [path copy]; _q = queue; _fd = -1; }
    return self;
}

- (int)bindPort:(uint16_t)port {
    int fd = socket(AF_INET6, SOCK_STREAM, 0);
    int one = 1, zero = 0;
    if (fd >= 0) {
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &zero, sizeof(zero));   // accept IPv4 too
        struct sockaddr_in6 a = {0};
        a.sin6_len = sizeof(a); a.sin6_family = AF_INET6; a.sin6_port = htons(port); a.sin6_addr = in6addr_any;
        if (bind(fd, (struct sockaddr *)&a, sizeof(a)) == 0 && listen(fd, 8) == 0) return fd;
        close(fd);
    }
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    struct sockaddr_in a4 = {0};
    a4.sin_len = sizeof(a4); a4.sin_family = AF_INET; a4.sin_port = htons(port); a4.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(fd, (struct sockaddr *)&a4, sizeof(a4)) == 0 && listen(fd, 8) == 0) return fd;
    close(fd);
    return -1;
}

- (BOOL)start:(NSError **)error {
    if (_src) return YES;
    for (uint16_t p = _wantPort; p <= _wantPort + 20; p++) {
        _fd = [self bindPort:p];
        if (_fd >= 0) { _port = p; break; }
    }
    if (_fd < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return NO;
    }
    SSNonBlocking(_fd);
    _src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)_fd, 0, _q);
    int fd = _fd;
    __weak SSWSListener *me = self;
    dispatch_source_set_event_handler(_src, ^{ [me acceptAll]; });
    dispatch_source_set_cancel_handler(_src, ^{ close(fd); });
    dispatch_resume(_src);
    SSLog(@"ws: listening on port %u", _port);
    return YES;
}

- (void)acceptAll {
    for (;;) {
        struct sockaddr_storage ss;
        socklen_t len = sizeof(ss);
        int c = accept(_fd, (struct sockaddr *)&ss, &len);
        if (c < 0) return;
        char host[INET6_ADDRSTRLEN] = "?";
        if (ss.ss_family == AF_INET6) {
            struct sockaddr_in6 *a = (struct sockaddr_in6 *)&ss;
            inet_ntop(AF_INET6, &a->sin6_addr, host, sizeof(host));
        } else if (ss.ss_family == AF_INET) {
            inet_ntop(AF_INET, &((struct sockaddr_in *)&ss)->sin_addr, host, sizeof(host));
        }
        NSString *peer = [NSString stringWithUTF8String:host];
        if ([peer hasPrefix:@"::ffff:"]) peer = [peer substringFromIndex:7];
        SSNonBlocking(c);
        int one = 1;
        setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
        setsockopt(c, SOL_SOCKET, SO_KEEPALIVE, &one, sizeof(one));
        SSWSConnection *conn = [[SSWSConnection alloc] initWithFD:c peer:peer path:_path queue:_q];
        if (self.onConnection) self.onConnection(conn);
        [conn start];
    }
}

- (void)stop {
    if (_src) { dispatch_source_cancel(_src); _src = nil; }
    _fd = -1;
    _port = 0;
}

- (void)dealloc { [self stop]; }

@end

// ---- connection -------------------------------------------------------------------
typedef NS_ENUM(int, SSWSState) { SSWSHTTP, SSWSOpen, SSWSClosing, SSWSClosed };

@implementation SSWSConnection {
    int _fd;
    NSString *_path;
    dispatch_queue_t _q;
    dispatch_source_t _rs, _ws, _timer;
    BOOL _wsSuspended;
    SSWSState _state;
    NSMutableData *_rx, *_tx, *_msg;
    NSUInteger _txOff;
    int _msgOpcode;
    NSTimeInterval _lastRx;
    SSWSConnection *_selfRef;          // alive until closed, whoever holds the object
}

- (instancetype)initWithFD:(int)fd peer:(NSString *)peer path:(NSString *)path queue:(dispatch_queue_t)q {
    if ((self = [super init])) {
        _fd = fd; _peer = [peer copy]; _path = [path copy]; _q = q;
        _rx = [NSMutableData data]; _tx = [NSMutableData data]; _msg = [NSMutableData data];
        _state = SSWSHTTP;
    }
    return self;
}

- (BOOL)open { return _state == SSWSOpen; }
- (NSUInteger)pendingBytes { return _tx.length - _txOff; }

- (void)start {
    _selfRef = self;
    _lastRx = [NSDate timeIntervalSinceReferenceDate];
    int fd = _fd;
    _rs = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, _q);
    _ws = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, (uintptr_t)fd, 0, _q);
    __weak SSWSConnection *me = self;
    dispatch_source_set_event_handler(_rs, ^{ [me readable]; });
    dispatch_source_set_event_handler(_ws, ^{ [me flush]; });
    // The read source owns the descriptor; the write source is always cancelled first.
    dispatch_source_set_cancel_handler(_rs, ^{ close(fd); });
    _wsSuspended = YES;
    dispatch_resume(_rs);
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _q);
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SS_WS_PING_EVERY * NSEC_PER_SEC)),
                              (uint64_t)(SS_WS_PING_EVERY * NSEC_PER_SEC), NSEC_PER_SEC);
    dispatch_source_set_event_handler(_timer, ^{ [me tick]; });
    dispatch_resume(_timer);
    // A peer that never finishes the upgrade is dropped.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), _q, ^{
        SSWSConnection *c = me;
        if (c && c->_state == SSWSHTTP) [c teardown:@"upgrade timed out"];
    });
}

- (void)tick {
    if (_state != SSWSOpen) return;
    if ([NSDate timeIntervalSinceReferenceDate] - _lastRx > SS_WS_DEAD_AFTER) { [self teardown:@"peer silent"]; return; }
    [self frame:0x9 bytes:"ss" length:2];
}

// ---- reading ----
- (void)readable {
    uint8_t buf[16384];
    BOOL eof = NO;
    for (;;) {
        ssize_t n = read(_fd, buf, sizeof(buf));
        if (n > 0) { [_rx appendBytes:buf length:(NSUInteger)n]; continue; }
        if (n == 0) eof = YES;
        else if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) eof = YES;
        break;
    }
    int64_t arrival = ss_now_us();
    _lastRx = [NSDate timeIntervalSinceReferenceDate];
    if (_state == SSWSHTTP) [self parseUpgrade];
    if (_state == SSWSOpen || _state == SSWSClosing) [self parseFrames:arrival];
    if (eof && _state != SSWSClosed) [self teardown:@"connection closed by peer"];
}

static NSString *SSHeader(NSArray *lines, NSString *name) {
    for (NSString *l in lines) {
        NSRange c = [l rangeOfString:@":"];
        if (c.location == NSNotFound) continue;
        if ([[[l substringToIndex:c.location] lowercaseString] isEqualToString:name])
            return [[l substringFromIndex:c.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    }
    return nil;
}

- (void)reply:(NSString *)status thenClose:(BOOL)close {
    NSString *r = [NSString stringWithFormat:@"HTTP/1.1 %@\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", status];
    [_tx appendData:[r dataUsingEncoding:NSUTF8StringEncoding]];
    [self flush];
    if (close) {
        _state = SSWSClosing;
        __weak SSWSConnection *me = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), _q, ^{ [me teardown:status]; });
    }
}

- (void)parseUpgrade {
    static const uint8_t sep[4] = {'\r', '\n', '\r', '\n'};
    NSRange r = [_rx rangeOfData:[NSData dataWithBytes:sep length:4] options:0 range:NSMakeRange(0, _rx.length)];
    if (r.location == NSNotFound) {
        if (_rx.length > SS_WS_MAX_HEADER) [self teardown:@"oversized request"];
        return;
    }
    NSString *head = [[NSString alloc] initWithData:[_rx subdataWithRange:NSMakeRange(0, r.location)] encoding:NSUTF8StringEncoding];
    [_rx replaceBytesInRange:NSMakeRange(0, NSMaxRange(r)) withBytes:NULL length:0];
    NSArray *lines = [head componentsSeparatedByString:@"\r\n"];
    NSArray *req = [lines.firstObject componentsSeparatedByString:@" "];
    NSString *target = req.count >= 2 ? req[1] : @"";
    NSRange q = [target rangeOfString:@"?"];
    if (q.location != NSNotFound) target = [target substringToIndex:q.location];
    NSString *key = SSHeader(lines, @"sec-websocket-key");
    if (req.count < 3 || ![req[0] isEqualToString:@"GET"]) { [self reply:@"405 Method Not Allowed" thenClose:YES]; return; }
    if (![target isEqualToString:_path]) { [self reply:@"404 Not Found" thenClose:YES]; return; }
    // Sendspin: reject any upgrade that carries an Origin header (keeps browsers out).
    if (SSHeader(lines, @"origin")) { SSLog(@"ws: refused %@: Origin header", _peer); [self reply:@"403 Forbidden" thenClose:YES]; return; }
    if (![[SSHeader(lines, @"upgrade") lowercaseString] isEqualToString:@"websocket"] || !key.length ||
        ![SSHeader(lines, @"sec-websocket-version") isEqualToString:@"13"]) {
        [self reply:@"400 Bad Request" thenClose:YES];
        return;
    }
    NSData *in = [[key stringByAppendingString:@"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"] dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char md[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(in.bytes, (CC_LONG)in.length, md);
    NSString *accept = [[NSData dataWithBytes:md length:sizeof(md)] base64EncodedStringWithOptions:0];
    NSString *resp = [NSString stringWithFormat:@"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                                                @"Connection: Upgrade\r\nSec-WebSocket-Accept: %@\r\n\r\n", accept];
    [_tx appendData:[resp dataUsingEncoding:NSUTF8StringEncoding]];
    _state = SSWSOpen;
    [self flush];
    SSLog(@"ws: %@ connected", _peer);
    void (^cb)(void) = self.onOpen;
    self.onOpen = nil;
    if (cb) cb();
}

- (void)parseFrames:(int64_t)arrival {
    while (_state == SSWSOpen || _state == SSWSClosing) {
        NSUInteger have = _rx.length;
        if (have < 2) return;
        const uint8_t *b = _rx.bytes;
        BOOL fin = (b[0] & 0x80) != 0, masked = (b[1] & 0x80) != 0;
        int op = b[0] & 0x0f;
        uint64_t n = b[1] & 0x7f;
        NSUInteger at = 2;
        if (b[0] & 0x70) { [self fail:1002 reason:@"reserved bits set"]; return; }
        if (n == 126) { if (have < 4) return; n = ((uint64_t)b[2] << 8) | b[3]; at = 4; }
        else if (n == 127) {
            if (have < 10) return;
            n = 0; for (int i = 0; i < 8; i++) n = (n << 8) | b[2 + i];
            at = 10;
        }
        if (!masked) { [self fail:1002 reason:@"unmasked client frame"]; return; }
        if (n > SS_WS_MAX_MESSAGE) { [self fail:1009 reason:@"frame too large"]; return; }
        NSUInteger maskAt = at;
        at += 4;
        if (have < at + n) return;
        NSMutableData *payload = [NSMutableData dataWithBytes:b + at length:(NSUInteger)n];
        uint8_t *p = payload.mutableBytes;
        const uint8_t *mk = b + maskAt;
        for (NSUInteger i = 0; i < n; i++) p[i] ^= mk[i & 3];
        [_rx replaceBytesInRange:NSMakeRange(0, at + (NSUInteger)n) withBytes:NULL length:0];

        if (op >= 0x8) {
            if (!fin || n > 125) { [self fail:1002 reason:@"bad control frame"]; return; }
            if (op == 0x8) {
                if (_state == SSWSOpen) [self frame:0x8 bytes:payload.bytes length:MIN(payload.length, (NSUInteger)2)];
                _state = SSWSClosing;
                __weak SSWSConnection *me = self;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), _q, ^{ [me teardown:@"closed by peer"]; });
                return;
            }
            if (op == 0x9) [self frame:0xA bytes:payload.bytes length:payload.length];
            continue;
        }
        if (_state != SSWSOpen) continue;
        if (op == 0x0) {
            if (!_msgOpcode) { [self fail:1002 reason:@"stray continuation"]; return; }
        } else if (op == 0x1 || op == 0x2) {
            if (_msgOpcode) { [self fail:1002 reason:@"interleaved message"]; return; }
            _msgOpcode = op;
            [_msg setLength:0];
        } else {
            [self fail:1002 reason:@"unknown opcode"];
            return;
        }
        if (_msg.length + payload.length > SS_WS_MAX_MESSAGE) { [self fail:1009 reason:@"message too large"]; return; }
        [_msg appendData:payload];
        if (fin) {
            int opcode = _msgOpcode;
            NSData *m = [_msg copy];
            _msgOpcode = 0;
            [_msg setLength:0];
            if (self.onMessage) self.onMessage(opcode, m, arrival);
        }
    }
}

- (void)fail:(uint16_t)code reason:(NSString *)reason {
    SSLog(@"ws: %@ protocol error: %@", _peer, reason);
    uint8_t c[2] = {(uint8_t)(code >> 8), (uint8_t)code};
    if (_state == SSWSOpen) [self frame:0x8 bytes:c length:2];
    _state = SSWSClosing;
    [self teardown:reason];
}

// ---- writing ----
- (void)frame:(int)op bytes:(const void *)bytes length:(size_t)len {
    if (_state != SSWSOpen && !(op == 0x8 || op == 0xA)) return;
    uint8_t h[10];
    size_t hl;
    h[0] = 0x80 | (uint8_t)op;
    if (len < 126) { h[1] = (uint8_t)len; hl = 2; }
    else if (len <= 0xffff) { h[1] = 126; h[2] = (uint8_t)(len >> 8); h[3] = (uint8_t)len; hl = 4; }
    else { h[1] = 127; for (int i = 0; i < 8; i++) h[9 - i] = (uint8_t)((uint64_t)len >> (8 * i)); hl = 10; }
    [_tx appendBytes:h length:hl];
    if (len) [_tx appendBytes:bytes length:len];
    [self flush];
}

- (void)sendText:(NSData *)utf8 { [self frame:0x1 bytes:utf8.bytes length:utf8.length]; }
- (void)sendBinary:(NSData *)data { [self frame:0x2 bytes:data.bytes length:data.length]; }
- (void)sendBinaryBytes:(const void *)bytes length:(size_t)len { [self frame:0x2 bytes:bytes length:len]; }

- (void)flush {
    if (_state == SSWSClosed) return;
    while (_txOff < _tx.length) {
        ssize_t n = write(_fd, (const uint8_t *)_tx.bytes + _txOff, _tx.length - _txOff);
        if (n > 0) { _txOff += (NSUInteger)n; continue; }
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) break;
        [self teardown:@"write failed"];
        return;
    }
    if (_txOff == _tx.length) {
        [_tx setLength:0];
        _txOff = 0;
        if (!_wsSuspended) { dispatch_suspend(_ws); _wsSuspended = YES; }
    } else {
        if (_txOff > 65536) { [_tx replaceBytesInRange:NSMakeRange(0, _txOff) withBytes:NULL length:0]; _txOff = 0; }
        if (_wsSuspended) { dispatch_resume(_ws); _wsSuspended = NO; }
    }
}

- (void)close {
    if (_state == SSWSClosed) return;
    if (_state == SSWSOpen) {
        uint8_t c[2] = {0x03, 0xe8};      // 1000 normal closure
        [self frame:0x8 bytes:c length:2];
        _state = SSWSClosing;
    }
    self.onMessage = nil;
    void (^cb)(NSString *) = self.onClose;
    self.onClose = nil;
    if (cb) cb(@"closed locally");
    __weak SSWSConnection *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), _q, ^{ [me teardown:@"closed"]; });
}

- (void)teardown:(NSString *)reason {
    if (_state == SSWSClosed) return;
    _state = SSWSClosed;
    if (_timer) { dispatch_source_cancel(_timer); _timer = nil; }
    if (_ws) {
        if (_wsSuspended) dispatch_resume(_ws);   // a suspended source must not be released
        dispatch_source_cancel(_ws);
        _ws = nil;
    }
    if (_rs) { dispatch_source_cancel(_rs); _rs = nil; }
    self.onMessage = nil;
    void (^cb)(NSString *) = self.onClose;
    self.onClose = nil;
    if (cb) cb(reason);
    SSWSConnection *keep = _selfRef;
    _selfRef = nil;
    (void)keep;
}

@end
