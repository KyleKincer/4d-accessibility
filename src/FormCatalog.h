#pragma once
#import <Foundation/Foundation.h>

// Native read-only form metadata catalog backed by loose Project/Sources/ files
// or a compiled .4DZ archive. Thread-safe with an LRU cache.
void AXBFormCatalogInitialize(NSString *structurePath);
void AXBFormCatalogShutdown(void);
// Returns JSON text for the given form (tableNum == 0 for project forms).
NSString *AXBFormCatalogMetadataJSON(NSInteger tableNum, NSString *formName);
// Changes whenever another project's forms are read from here, or none are. Never 0. Thread-safe.
uint64_t AXBFormCatalogGeneration(void);
// Every form's key: "Forms/<name>" or "TableForms/<table>/<name>".
NSArray<NSString *> *AXBFormCatalogKeys(void);
// A form's definition, with the objects of the forms it inherits added to its pages; nil if unread.
NSDictionary *AXBFormCatalogDefinition(NSString *key);
// Exposed for native unit tests without 4DPluginAPI.
void AXBFormCatalogSetProjectForTesting(NSString *structurePath);
