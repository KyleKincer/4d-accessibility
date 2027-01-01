#import <Foundation/Foundation.h>

// Logical order and expensive cell values have independent lifetimes. All
// methods are thread-safe and use cached data only; none enter 4D or AppKit.
NSString *AXBValidateGrid(id descriptor);
// A host may send a grid whose rows are the positional keys "1" to N as rowCount: N, instead of
// every key. Expands those grids in an envelope's nodes (snapshot.nodes and snapshot.changed) to
// the full rows; the keys for one count are built once and shared. Anything else is unchanged.
id AXBExpandGridRows(id envelope);
NSString *AXBValidateGridChange(NSDictionary *previous, NSDictionary *next);
NSString *AXBValidateGridPage(id page);
NSString *AXBValidateGridPageForDescriptor(NSDictionary *page, NSDictionary *descriptor);
BOOL AXBGridRowAllowsEditing(NSDictionary *descriptor, NSString *row);
BOOL AXBGridRowAllowsSelection(NSDictionary *descriptor, NSString *row);
// Where a row of a layout with uniformRows is, [top, height]. With shownRows, the rows on screen are
// where it says, and those before and after follow from its ends at the uniform height.
NSArray *AXBGridUniformRow(NSDictionary *layout, NSUInteger row);
BOOL AXBGridSelectionKnown(NSDictionary *descriptor);
BOOL AXBGridRowIsGroup(NSDictionary *descriptor, NSString *row);
BOOL AXBGridRowAllowsDisclosure(NSDictionary *descriptor, NSString *row);
NSDictionary *AXBGridGroupActionState(NSDictionary *descriptor, NSString *row);

@interface AXBGrid : NSObject
@property(nonatomic, readonly) NSString *nodeID;
@property(nonatomic, readonly) NSDictionary *descriptor;
@property(nonatomic, readonly) BOOL active;
@property(nonatomic, readonly) NSUInteger cachedPageCount;
@property(nonatomic, readonly) NSDictionary *cacheSnapshot;
- (instancetype)initWithNode:(NSString *)nodeID descriptor:(NSDictionary *)descriptor;
// Call only with validated, immutable JSON from the session exchange.
- (void)update:(NSDictionary *)descriptor;
- (NSUInteger)indexOfRow:(NSString *)key;
- (NSUInteger)indexOfColumn:(NSString *)key;
- (NSArray<NSString *> *)disclosedChildrenOfRow:(NSString *)key;
- (NSDictionary *)cachedCellForRow:(NSString *)row column:(NSString *)column;
- (NSDictionary *)cellForRow:(NSString *)row column:(NSString *)column now:(NSTimeInterval)now;
// Queue a visible cell's page unless it was read at or after a time.
- (void)warmRow:(NSString *)row column:(NSString *)column since:(NSTimeInterval)time now:(NSTimeInterval)now;
// Requests are read-only and separate from the single-flight action queue.
- (NSArray *)takeRequestsAtTime:(NSTimeInterval)now;
- (BOOL)hasQueuedRequests;
// Whether an accessibility client, not the bridge's own warming of visible cells, has asked for a
// value the cache lacks or has held over half a second. Admits those requests: from the first call
// on, takeRequestsAtTime: leaves a client's later request queued until the next call, so the host
// always knows of it before describing the grid that answers it. A request is reported until taken.
- (BOOL)admitClientRequests;
// A stale generation/order response is ignored. Invalid current data rejects.
- (BOOL)acceptPage:(NSDictionary *)page now:(NSTimeInterval)now;
// What clients were last given for a row: {cells: {column: {value, checked}}}, without protected,
// unread or button cells, or nil when nothing was read. A client can have edited the row, and the
// application worked out its other cells again, since: edited then names the columns edited.
- (NSDictionary *)publishedRow:(NSString *)row;
// A cell is open for typing, or an edit of it ended. Its row is read again when ended.
- (void)noteEditOfRow:(NSString *)row column:(NSString *)column ended:(BOOL)ended now:(NSTimeInterval)now;
// Ask the host for a row's pages again now; what they hold stays readable until they arrive.
- (void)expireRow:(NSString *)row;
- (void)invalidate;
@end

// Marks the cell reads inside `block`, on the main thread, as the bridge's own.
void AXBWithoutClientReads(void (^block)(void));
