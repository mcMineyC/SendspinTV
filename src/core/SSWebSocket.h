// A minimal RFC 6455 WebSocket server on BSD sockets and GCD (iOS 8 has no WebSocket
// API at all). Sendspin servers dial players, so the Apple TV is the WebSocket server.
//
// Everything runs on the queue passed in; callbacks arrive on it too.

#import <Foundation/Foundation.h>

@class SSWSConnection;

@interface SSWSListener : NSObject
// Binds an IPv4+IPv6 listener on `port`, or the next free port above it (up to +20).
- (instancetype)initWithPort:(uint16_t)port path:(NSString *)path queue:(dispatch_queue_t)queue;
@property (nonatomic, copy) void (^onConnection)(SSWSConnection *conn);
@property (nonatomic, readonly) uint16_t port;     // 0 until started
- (BOOL)start:(NSError **)error;
- (void)stop;
@end

@interface SSWSConnection : NSObject
@property (nonatomic, readonly, copy) NSString *peer;
@property (nonatomic, readonly) BOOL open;
@property (nonatomic, copy) void (^onOpen)(void);       // after the 101 reply
// opcode 1 = text, 2 = binary. `arrivalUs` is ss_now_us() when the last byte was read.
@property (nonatomic, copy) void (^onMessage)(int opcode, NSData *data, int64_t arrivalUs);
@property (nonatomic, copy) void (^onClose)(NSString *reason);
- (void)sendText:(NSData *)utf8;
- (void)sendBinary:(NSData *)data;
- (void)sendBinaryBytes:(const void *)bytes length:(size_t)len;
- (void)close;                      // close frame, flush, then shut the socket
- (NSUInteger)pendingBytes;         // queued, not yet written
@end
