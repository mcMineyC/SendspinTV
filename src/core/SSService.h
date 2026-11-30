// The Sendspin player service: advertises `_sendspin._tcp` over mDNS, accepts the
// server's WebSocket, runs the Noise handshake, clock sync and the roles (player,
// controller, metadata, artwork, color), and feeds SSAudio.
//
// Protocol work happens on a private serial queue. What the UI needs is mirrored
// into SSNowState on the main queue, with SSStateChanged posted after each change.

#import <Foundation/Foundation.h>

extern NSString *const SSStateChanged;          // main queue; object is the SSNowState
extern NSString *const SSPlaybackArrived;       // main queue: a server started playing here

@interface SSNowState : NSObject
// service
@property (nonatomic) BOOL advertising;
@property (nonatomic) uint16_t port;
@property (nonatomic, copy) NSString *serviceError;
@property (nonatomic, copy) NSString *lastIssue;         // why a server couldn't connect, if one tried and failed
// connection (the admitted server)
@property (nonatomic) BOOL connected;
@property (nonatomic, copy) NSString *serverName, *serverId, *serverAddress;
@property (nonatomic) BOOL paired;                      // session keyed by a long-term PSK
@property (nonatomic) BOOL awaitingApproval;            // connected, but the server activated nothing yet
@property (nonatomic, copy) NSArray *activities, *activeRoles;
@property (nonatomic, copy) NSString *pairingStatus;     // nil, or a sentence for the UI
// group
@property (nonatomic, copy) NSString *groupName, *groupId, *playbackState;   // 'playing' | 'stopped'
// player
@property (nonatomic) BOOL streaming;                   // player stream active
@property (nonatomic, copy) NSString *formatText;       // "PCM 48 kHz 16-bit stereo"
// metadata (nil when the role is inactive or the server sent none)
@property (nonatomic, copy) NSDictionary *metadata;     // title, artist, album_artist, album, year, track, progress, timestamp
// artwork channel 0, as encoded by the server
@property (nonatomic, copy) NSData *artwork;
@property (nonatomic) NSUInteger artworkGeneration;
// color role: name -> @[r, g, b]
@property (nonatomic, copy) NSDictionary *colors;
// controller role
@property (nonatomic, copy) NSDictionary *controller;   // supported_commands, volume, muted, repeat, shuffle, seek_max_ms

- (BOOL)isPlaying;                                      // group playing and our player streaming
- (BOOL)canCommand:(NSString *)cmd;                     // listed in the controller's supported_commands
// Position in the current track (ms) and its duration (0 = unknown), extrapolated to now.
- (double)trackPositionMs;
- (double)trackDurationMs;
@end

@interface SSService : NSObject
+ (SSService *)shared;
@property (nonatomic, readonly) SSNowState *state;      // main queue only

- (void)start;                                          // main queue; idempotent
- (void)stop;                                           // goodbye to the server, stop advertising
- (void)restart;                                        // re-advertise (after a name change) and reconnect
@property (nonatomic, readonly) BOOL started;

// Controller role (no-ops for commands the server didn't offer).
- (void)command:(NSString *)cmd;                        // play, pause, next, previous, ...
- (void)seekRelativeMs:(NSInteger)offset;
- (void)seekToMs:(NSInteger)position;

// This player's own settings, reported to the server.
- (void)setPlayerVolume:(NSInteger)volume;
- (void)setPlayerMuted:(BOOL)muted;
- (void)setOutputDelayMs:(NSInteger)ms;
- (void)setUnpairedAccess:(BOOL)on;

- (void)forgetServer:(NSString *)serverId;             // drop its pairing record (and its connection)
- (NSString *)debugSummary;                             // one line: sync, buffer, corrections
@end
