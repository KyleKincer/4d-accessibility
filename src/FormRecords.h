#pragma once
#import <Cocoa/Cocoa.h>

// Facts about a form's objects that 4D neither draws nor reports to a plugin outside its own
// processes: whether an object is enabled, and how far a list box is scrolled. They are read from
// 4D's own records in this process. No 4D code runs and nothing is changed.
//
// The records are private to 4D, so they are used only on the version they were checked on, 4D 20.8.
// Every read is bounded and can fail, and an object counts only when its record names it. An
// answer is nil whenever anything does not fit.

// Whether the object at a path of object names, through its subforms, is enabled, with every
// subform that holds it. Nil for objects that have no such state.
NSNumber *AXBRecordEnabled(NSWindow *window, NSArray<NSString *> *path);
// The row of the list box at the path whose cell is open for typing, from 1; 0 when none is.
NSInteger AXBRecordOpenRow(NSWindow *window, NSArray<NSString *> *path);
// How far the list box at the path is scrolled down, in points.
NSNumber *AXBRecordScrollTop(NSWindow *window, NSArray<NSString *> *path);
// The columns the list box at the path shows, in their order, each with its object "name" and its
// "width" in points, as code or the user last left them; nil when any of them cannot be read.
NSArray<NSDictionary *> *AXBRecordColumns(NSWindow *window, NSArray<NSString *> *path);
// How far the list box at the path is scrolled sideways, in points; nil also when it has columns
// that do not scroll.
NSNumber *AXBRecordScrollLeft(NSWindow *window, NSArray<NSString *> *path);
// The object name of the column whose cell is open for typing; nil when none is.
NSString *AXBRecordOpenColumn(NSWindow *window, NSArray<NSString *> *path);
// How high the titles above the list box's rows are, in points; 0 when it shows none.
NSNumber *AXBRecordHeaderHeight(NSWindow *window, NSArray<NSString *> *path);
// The path of the object that has 4D's keyboard focus, through its subforms. It tells apart objects
// of the same name in different subforms. Nil when none has it, or its record is not on the form.
NSArray<NSString *> *AXBRecordFocusedPath(NSWindow *window);
// The first row the list subform at the path shows, from 1, and the row that has the focus, 0 when
// none has; NO when its record does not hold them.
BOOL AXBRecordListRows(NSWindow *window, NSArray<NSString *> *path, NSInteger *row, NSInteger *first);
