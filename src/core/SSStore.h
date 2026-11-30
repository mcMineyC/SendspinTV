// Everything the player keeps across reboots: its Noise identity, its pairing PSK,
// pairing records, the last-playback server, and the user's settings.
//
// Kept as JSON in /var/mobile/Library/Preferences/org.sendspin.atv3.json, mode 0600
// because it holds private keys. Safe to use from any thread.

#import <Foundation/Foundation.h>

extern NSString *const SSSettingsChanged;   // posted on the main queue

@interface SSPairingRecord : NSObject
@property (nonatomic, copy) NSString *serverId;     // base64url static key
@property (nonatomic, copy) NSData *psk;            // 32 bytes
@property (nonatomic, copy) NSString *serverName;
@property (nonatomic) NSTimeInterval lastUsed;
@end

@interface SSStore : NSObject
+ (SSStore *)shared;
+ (void)setPath:(NSString *)path;                   // before first use (Mac harness)

// identity (created on first use)
@property (nonatomic, readonly) NSData *identityPrivate, *identityPublic;   // 32 bytes each
@property (nonatomic, readonly) NSString *clientId;                         // base64url(public)
@property (nonatomic, readonly) NSData *pairingPSK;                         // 32 bytes
- (NSString *)pairingToken;                                                 // "SP:0…"
- (void)regeneratePairingPSK;                                               // invalidates the old token

// pairing records
- (NSArray *)records;                                                       // SSPairingRecord, newest first
- (SSPairingRecord *)recordForServer:(NSString *)serverId;
- (SSPairingRecord *)recordForPskId:(NSData *)pskId;
- (void)saveRecord:(NSString *)serverId psk:(NSData *)psk name:(NSString *)name keepingServer:(NSString *)openServer;
- (void)removeRecord:(NSString *)serverId;
- (void)touchRecord:(NSString *)serverId name:(NSString *)name;

@property (nonatomic, copy) NSString *lastPlaybackServer;

// settings
@property (nonatomic, copy) NSString *playerName;
@property (nonatomic) BOOL configured;               // a name was chosen: run at boot
@property (nonatomic) NSInteger volume;              // 0-100
@property (nonatomic) BOOL muted;
@property (nonatomic) NSInteger outputDelayMs;       // 0-5000
@property (nonatomic) BOOL unpairedAccess;
@property (nonatomic) BOOL autoShow;                 // open Now Playing when music is sent here

// Spec helpers.
+ (NSString *)b64url:(NSData *)data;
+ (NSData *)unb64url:(NSString *)s;
+ (NSString *)tokenForKey:(NSData *)key psk:(NSData *)psk;
@end
