#pragma once

#include <QByteArray>
#include <QString>
#include <QStringList>
#include <functional>

namespace pob {

// One-time, non-destructive copy of legacy user data from the old
// Documents/Path of Building folder into the new OS app-data
// (<GenericDataLocation>/Path of Building) folder.
//
// Invariants:
//  - Runs before the Lua engine loads Settings.xml or scans Builds/.
//  - Skips when POB_USER_DIR is set or in developer runs from a source tree.
//  - Copies only when the new folder has no Settings.xml and no builds
//    (unless a previous copy left the in-progress marker behind) and the old
//    Documents folder actually contains Settings.xml or builds.
//  - Never moves, modifies, or deletes old files, and never overwrites a file
//    already present in the new folder.
//  - Rewrites Settings.xml buildPath (and BUILD-mode last-build path) only
//    when it points into the old Documents/Path of Building location; leaves
//    all other custom paths untouched.
//  - On any read/copy failure, keeps the in-progress marker so a half-finished
//    copy never counts as done, returns a plain-word message naming the folder
//    to copy by hand, and retries automatically on the next startup.
struct MigrationOptions {
    // Optional test seam: invoked before copying a file with its path relative
    // to oldRoot (e.g. "Settings.xml" or "Builds/Sub/Foo.xml"). Returning false
    // simulates a mid-copy failure/interruption without mutating real files.
    std::function<bool(const QString& relPath, QString& errOut)> beforeCopyFile;
};

struct MigrationResult {
    enum class Status {
        Skipped,      // No migration needed (already populated, no old data, or same dir)
        Migrated,     // All settings/builds copied cleanly (or resumed to completion)
        Incomplete    // At least one file/folder failed; marker kept to retry next launch
    };

    Status status = Status::Skipped;
    int filesCopied = 0;
    int filesSkippedExisting = 0;
    QString oldRoot;
    QString newRoot;
    QStringList failedItems;
    QString warningMessage; // Plain-word user-facing message when status == Incomplete
};

constexpr const char* kMigrationMarkerName = ".pob-migration-in-progress";
constexpr const char* kMigrationTempSuffix = ".pob-migrate.tmp";

// Returns true when this launch is a developer run from a source checkout
// (matches src/Launch.lua + src/Modules/Main.lua devMode / standalone checks).
bool isDeveloperSourceTreeRun(const QString& srcDir, const QString& runtimeDir, bool devModeFlag);

// Returns true when startup migration should run (neither POB_USER_DIR nor dev run).
bool shouldRunStartupMigration(const QString& srcDir, const QString& runtimeDir,
                               bool devModeFlag, const QString& userDirEnvOverride);

// Rewrites Settings.xml content in memory so Build save path (and BUILD-mode
// last-opened build arg) pointing inside oldRoot uses newRoot instead.
// Any custom path outside oldRoot is left untouched.
QByteArray rewriteSettingsXmlPaths(const QByteArray& rawXml,
                                   const QString& oldRoot,
                                   const QString& newRoot,
                                   bool* changedOut = nullptr);

// Runs the one-time copy from oldRoot (e.g. <Documents>/Path of Building) into
// newRoot (e.g. <GenericDataLocation>/Path of Building).
MigrationResult migrateUserData(const QString& oldRoot,
                                const QString& newRoot,
                                const MigrationOptions& opts = {});

} // namespace pob
