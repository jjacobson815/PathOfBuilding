#include <QtTest/QtTest>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QTemporaryDir>

#include "UserDataMigration.h"

#ifdef Q_OS_WIN
#include <windows.h>
#else
#include <sys/stat.h>
#include <unistd.h>
#endif

namespace {

bool writeBytes(const QString& path, const QByteArray& data) {
    QDir().mkpath(QFileInfo(path).absolutePath());
    QFile f(path);
    if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate)) return false;
    return f.write(data) == data.size() && f.flush();
}

QByteArray readBytes(const QString& path) {
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) return {};
    return f.readAll();
}

} // namespace

class TestUserDataMigration : public QObject {
    Q_OBJECT

private slots:
    void firstStartWithOldData() {
        QTemporaryDir tmp;
        QVERIFY(tmp.isValid());

        const QString oldRoot = tmp.path() + QStringLiteral("/OldDocs/Path of Building");
        const QString newRoot = tmp.path() + QStringLiteral("/NewAppData/Path of Building");

        const QByteArray oldBuild = "<PathOfBuilding><Build level=\"90\" className=\"Witch\"/></PathOfBuilding>\n";
        const QByteArray oldSettings =
            ("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
             "<PathOfBuilding>\n"
             "\t<Mode mode=\"BUILD\">\n"
             "\t\t<Arg string=\"" + oldRoot + "/Builds/Starter.xml\"/>\n"
             "\t\t<Arg string=\"Starter\"/>\n"
             "\t</Mode>\n"
             "\t<Misc buildSortMode=\"NAME\" buildPath=\"" + oldRoot + "/Builds/\" showWarnings=\"true\"/>\n"
             "</PathOfBuilding>\n").toUtf8();

        QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/Starter.xml"), oldBuild));
        QVERIFY(writeBytes(oldRoot + QStringLiteral("/Settings.xml"), oldSettings));

        const pob::MigrationResult r = pob::migrateUserData(oldRoot, newRoot);
        QCOMPARE(r.status, pob::MigrationResult::Status::Migrated);
        QCOMPARE(r.filesCopied, 2);
        QVERIFY(r.failedItems.isEmpty());
        QVERIFY(r.warningMessage.isEmpty());

        // New folder received build and updated Settings.xml; marker cleaned up.
        QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/Starter.xml")), oldBuild);
        const QString newSettings = QString::fromUtf8(readBytes(newRoot + QStringLiteral("/Settings.xml")));
        QVERIFY(newSettings.contains(QStringLiteral("buildPath=\"") + newRoot + QStringLiteral("/Builds/\"")));
        QVERIFY(newSettings.contains(QStringLiteral("string=\"") + newRoot + QStringLiteral("/Builds/Starter.xml\"")));
        QVERIFY(!QFileInfo::exists(newRoot + QLatin1Char('/') + QLatin1String(pob::kMigrationMarkerName)));

        // Old folder was never moved, changed, or deleted.
        QCOMPARE(readBytes(oldRoot + QStringLiteral("/Builds/Starter.xml")), oldBuild);
        QCOMPARE(readBytes(oldRoot + QStringLiteral("/Settings.xml")), oldSettings);
    }

    void secondStart() {
        QTemporaryDir tmp;
        QVERIFY(tmp.isValid());

        const QString oldRoot = tmp.path() + QStringLiteral("/OldDocs/Path of Building");
        const QString newRoot = tmp.path() + QStringLiteral("/NewAppData/Path of Building");

        QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/Starter.xml"), "<build v=\"1\"/>"));
        QVERIFY(writeBytes(oldRoot + QStringLiteral("/Settings.xml"), "<PathOfBuilding><Misc/></PathOfBuilding>"));

        const pob::MigrationResult first = pob::migrateUserData(oldRoot, newRoot);
        QCOMPARE(first.status, pob::MigrationResult::Status::Migrated);

        // Mutate new folder and add a new file to old folder; second start must skip.
        const QByteArray editedBuild = "<build v=\"2-edited-in-new\"/>";
        QVERIFY(writeBytes(newRoot + QStringLiteral("/Builds/Starter.xml"), editedBuild));
        QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/AddedLater.xml"), "<build v=\"later\"/>"));

        const pob::MigrationResult second = pob::migrateUserData(oldRoot, newRoot);
        QCOMPARE(second.status, pob::MigrationResult::Status::Skipped);
        QCOMPARE(second.filesCopied, 0);
        QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/Starter.xml")), editedBuild);
        QVERIFY(!QFileInfo::exists(newRoot + QStringLiteral("/Builds/AddedLater.xml")));
    }

    void newFolderAlreadyInUse() {
        // Case A: new folder already has Settings.xml (no builds)
        {
            QTemporaryDir tmp;
            QVERIFY(tmp.isValid());
            const QString oldRoot = tmp.path() + QStringLiteral("/OldA/Path of Building");
            const QString newRoot = tmp.path() + QStringLiteral("/NewA/Path of Building");

            QVERIFY(writeBytes(oldRoot + QStringLiteral("/Settings.xml"), "<old-settings/>"));
            QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/Old.xml"), "<old-build/>"));
            QVERIFY(writeBytes(newRoot + QStringLiteral("/Settings.xml"), "<existing-new-settings/>"));

            const pob::MigrationResult r = pob::migrateUserData(oldRoot, newRoot);
            QCOMPARE(r.status, pob::MigrationResult::Status::Skipped);
            QCOMPARE(readBytes(newRoot + QStringLiteral("/Settings.xml")), QByteArray("<existing-new-settings/>"));
            QVERIFY(!QFileInfo::exists(newRoot + QStringLiteral("/Builds/Old.xml")));
        }

        // Case B: new folder already has a build (no Settings.xml)
        {
            QTemporaryDir tmp;
            QVERIFY(tmp.isValid());
            const QString oldRoot = tmp.path() + QStringLiteral("/OldB/Path of Building");
            const QString newRoot = tmp.path() + QStringLiteral("/NewB/Path of Building");

            QVERIFY(writeBytes(oldRoot + QStringLiteral("/Settings.xml"), "<old-settings/>"));
            QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/Old.xml"), "<old-build/>"));
            QVERIFY(writeBytes(newRoot + QStringLiteral("/Builds/Sub/Existing.xml"), "<existing-new-build/>"));

            const pob::MigrationResult r = pob::migrateUserData(oldRoot, newRoot);
            QCOMPARE(r.status, pob::MigrationResult::Status::Skipped);
            QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/Sub/Existing.xml")), QByteArray("<existing-new-build/>"));
            QVERIFY(!QFileInfo::exists(newRoot + QStringLiteral("/Settings.xml")));
            QVERIFY(!QFileInfo::exists(newRoot + QStringLiteral("/Builds/Old.xml")));
        }
    }

    void noOldData() {
        QTemporaryDir tmp;
        QVERIFY(tmp.isValid());

        // Case A: old folder does not exist at all
        const QString missingOld = tmp.path() + QStringLiteral("/DoesNotExist/Path of Building");
        const QString newA = tmp.path() + QStringLiteral("/NewA/Path of Building");
        const pob::MigrationResult rA = pob::migrateUserData(missingOld, newA);
        QCOMPARE(rA.status, pob::MigrationResult::Status::Skipped);
        QVERIFY(!QDir(newA).exists());

        // Case B: old folder exists with only empty Builds/ subfolders
        const QString emptyOld = tmp.path() + QStringLiteral("/EmptyOld/Path of Building");
        const QString newB = tmp.path() + QStringLiteral("/NewB/Path of Building");
        QVERIFY(QDir().mkpath(emptyOld + QStringLiteral("/Builds/EmptySub")));
        const pob::MigrationResult rB = pob::migrateUserData(emptyOld, newB);
        QCOMPARE(rB.status, pob::MigrationResult::Status::Skipped);
        QVERIFY(!QDir(newB).exists());
    }

    void nestedBuildFolders() {
        QTemporaryDir tmp;
        QVERIFY(tmp.isValid());

        const QString oldRoot = tmp.path() + QStringLiteral("/OldDocs/Path of Building");
        const QString newRoot = tmp.path() + QStringLiteral("/NewAppData/Path of Building");

        QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/Top.xml"), "<top/>"));
        QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/3.28/Bossing/Uber.xml"), "<uber/>"));
        QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/3.28/Mapping/Zoom.xml"), "<zoom/>"));
        QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/Archive/2024/Legacy.xml"), "<legacy/>"));
        QVERIFY(QDir().mkpath(oldRoot + QStringLiteral("/Builds/EmptyGroup")));

        const pob::MigrationResult r = pob::migrateUserData(oldRoot, newRoot);
        QCOMPARE(r.status, pob::MigrationResult::Status::Migrated);
        QCOMPARE(r.filesCopied, 4);

        QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/Top.xml")), QByteArray("<top/>"));
        QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/3.28/Bossing/Uber.xml")), QByteArray("<uber/>"));
        QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/3.28/Mapping/Zoom.xml")), QByteArray("<zoom/>"));
        QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/Archive/2024/Legacy.xml")), QByteArray("<legacy/>"));
        QVERIFY(QDir(newRoot + QStringLiteral("/Builds/EmptyGroup")).exists());

        // Old nested files still intact.
        QCOMPARE(readBytes(oldRoot + QStringLiteral("/Builds/3.28/Bossing/Uber.xml")), QByteArray("<uber/>"));
    }

    void customBuildPath() {
        QTemporaryDir tmp;
        QVERIFY(tmp.isValid());

        const QString oldRoot = tmp.path() + QStringLiteral("/OneDrive/Documents/Path of Building");
        const QString newRoot = tmp.path() + QStringLiteral("/AppData/Local/Path of Building");
        const QString customDir = tmp.path() + QStringLiteral("/CustomBuilds/");

        // 1. Custom path outside old Documents must be left completely alone.
        const QByteArray customXml =
            ("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
             "<PathOfBuilding>\n"
             "\t<Mode mode=\"BUILD\"><Arg string=\"" + customDir + "Mine.xml\"/></Mode>\n"
             "\t<Misc buildPath=\"" + customDir + "\" showWarnings=\"true\"/>\n"
             "</PathOfBuilding>\n").toUtf8();

        QVERIFY(writeBytes(oldRoot + QStringLiteral("/Settings.xml"), customXml));
        const pob::MigrationResult r = pob::migrateUserData(oldRoot, newRoot);
        QCOMPARE(r.status, pob::MigrationResult::Status::Migrated);
        QCOMPARE(readBytes(newRoot + QStringLiteral("/Settings.xml")), customXml);

        // 2. Old Documents path with Windows backslashes and subfolder is updated.
        const QString oldWinBackslash = QDir::toNativeSeparators(oldRoot + QStringLiteral("/Builds/League"));
        const QByteArray oldSubXml =
            ("<PathOfBuilding><Misc buildPath=\"" + oldWinBackslash + "\" /></PathOfBuilding>").toUtf8();
        bool changed = false;
        const QByteArray rewrittenSub = pob::rewriteSettingsXmlPaths(oldSubXml, oldRoot, newRoot, &changed);
        QVERIFY(changed);
        QVERIFY(QString::fromUtf8(rewrittenSub).contains(
            QStringLiteral("buildPath=\"") + newRoot + QStringLiteral("/Builds/League/\"")));

        // 3. Similar prefix ("Path of Building Extra") is NOT rewritten.
        const QByteArray similarPrefixXml =
            ("<PathOfBuilding><Misc buildPath=\"" + oldRoot + " Extra/Builds/\" /></PathOfBuilding>").toUtf8();
        bool changedSimilar = false;
        const QByteArray unchangedSimilar = pob::rewriteSettingsXmlPaths(
            similarPrefixXml, oldRoot, newRoot, &changedSimilar);
        QVERIFY(!changedSimilar);
        QCOMPARE(unchangedSimilar, similarPrefixXml);
    }

    void unreadableFile() {
        QTemporaryDir tmp;
        QVERIFY(tmp.isValid());

        const QString oldRoot = tmp.path() + QStringLiteral("/OldDocs/Path of Building");
        const QString newRoot = tmp.path() + QStringLiteral("/NewAppData/Path of Building");

        const QString goodPath = oldRoot + QStringLiteral("/Builds/Good.xml");
        const QString lockedPath = oldRoot + QStringLiteral("/Builds/Locked.xml");
        QVERIFY(writeBytes(goodPath, "<good/>"));
        QVERIFY(writeBytes(lockedPath, "<locked/>"));
        QVERIFY(writeBytes(oldRoot + QStringLiteral("/Settings.xml"), "<PathOfBuilding><Misc/></PathOfBuilding>"));

        // Lock Locked.xml at the OS level so QFile::open(ReadOnly) genuinely fails.
        pob::MigrationOptions opts;
#ifdef Q_OS_WIN
        const QString nativeLocked = QDir::toNativeSeparators(lockedPath);
        HANDLE lockHandle = CreateFileW(
            reinterpret_cast<const wchar_t*>(nativeLocked.utf16()),
            GENERIC_READ | GENERIC_WRITE,
            0, // exclusive lock: blocks all other readers
            nullptr,
            OPEN_EXISTING,
            FILE_ATTRIBUTE_NORMAL,
            nullptr);
        QVERIFY(lockHandle != INVALID_HANDLE_VALUE);
#else
        bool usedChmod = false;
        if (geteuid() != 0) {
            QCOMPARE(::chmod(QFile::encodeName(lockedPath).constData(), 0), 0);
            usedChmod = true;
        } else {
            opts.beforeCopyFile = [](const QString& rel, QString& err) {
                if (rel == QLatin1String("Builds/Locked.xml")) {
                    err = QStringLiteral("permission denied");
                    return false;
                }
                return true;
            };
        }
#endif

        // Run 1: Good.xml & Settings.xml copy, Locked.xml fails -> Incomplete,
        // marker kept, warning names old & new folders in plain words.
        const pob::MigrationResult r1 = pob::migrateUserData(oldRoot, newRoot, opts);

#ifdef Q_OS_WIN
        CloseHandle(lockHandle);
#else
        if (usedChmod) {
            QCOMPARE(::chmod(QFile::encodeName(lockedPath).constData(), 0644), 0);
        }
#endif

        QCOMPARE(r1.status, pob::MigrationResult::Status::Incomplete);
        QVERIFY(r1.failedItems.contains(QStringLiteral("Builds/Locked.xml")));
        QVERIFY(!r1.warningMessage.isEmpty());
        QVERIFY(r1.warningMessage.contains(QDir::toNativeSeparators(oldRoot)));
        QVERIFY(r1.warningMessage.contains(QDir::toNativeSeparators(newRoot)));
        QVERIFY(QFileInfo::exists(newRoot + QLatin1Char('/') + QLatin1String(pob::kMigrationMarkerName)));
        QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/Good.xml")), QByteArray("<good/>"));
        QVERIFY(!QFileInfo::exists(newRoot + QStringLiteral("/Builds/Locked.xml")));

        // Modify already-copied Good.xml in new folder to confirm retry won't overwrite it.
        QVERIFY(writeBytes(newRoot + QStringLiteral("/Builds/Good.xml"), "<good-user-edited/>"));

        // Run 2 (now readable): retries, copies Locked.xml, keeps edited Good.xml, clears marker.
        const pob::MigrationResult r2 = pob::migrateUserData(oldRoot, newRoot);
        QCOMPARE(r2.status, pob::MigrationResult::Status::Migrated);
        QCOMPARE(r2.filesCopied, 1);
        QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/Locked.xml")), QByteArray("<locked/>"));
        QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/Good.xml")), QByteArray("<good-user-edited/>"));
        QVERIFY(!QFileInfo::exists(newRoot + QLatin1Char('/') + QLatin1String(pob::kMigrationMarkerName)));

        // Run 3: now skipped.
        const pob::MigrationResult r3 = pob::migrateUserData(oldRoot, newRoot);
        QCOMPARE(r3.status, pob::MigrationResult::Status::Skipped);
    }

    void copyInterruptedHalfway() {
        // Subcase A: crash left marker, one completed file, and one stale .tmp file.
        {
            QTemporaryDir tmp;
            QVERIFY(tmp.isValid());
            const QString oldRoot = tmp.path() + QStringLiteral("/OldDocs/Path of Building");
            const QString newRoot = tmp.path() + QStringLiteral("/NewAppData/Path of Building");

            QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/First.xml"), "<first-old/>"));
            QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/Second.xml"), "<second-complete/>"));
            QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/Sub/Third.xml"), "<third-complete/>"));
            QVERIFY(writeBytes(oldRoot + QStringLiteral("/Settings.xml"), "<PathOfBuilding><Misc/></PathOfBuilding>"));

            // Simulate half-finished prior run
            QVERIFY(writeBytes(newRoot + QLatin1Char('/') + QLatin1String(pob::kMigrationMarkerName), "in-progress\n"));
            QVERIFY(writeBytes(newRoot + QStringLiteral("/Builds/First.xml"), "<first-already-copied/>"));
            QVERIFY(writeBytes(newRoot + QStringLiteral("/Builds/Second.xml") + QLatin1String(pob::kMigrationTempSuffix),
                               "<partial-garbage"));

            const pob::MigrationResult r = pob::migrateUserData(oldRoot, newRoot);
            QCOMPARE(r.status, pob::MigrationResult::Status::Migrated);
            QCOMPARE(r.filesCopied, 3); // Second.xml, Sub/Third.xml, Settings.xml
            QCOMPARE(r.filesSkippedExisting, 1); // First.xml preserved
            QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/First.xml")), QByteArray("<first-already-copied/>"));
            QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/Second.xml")), QByteArray("<second-complete/>"));
            QCOMPARE(readBytes(newRoot + QStringLiteral("/Builds/Sub/Third.xml")), QByteArray("<third-complete/>"));
            QVERIFY(QFileInfo::exists(newRoot + QStringLiteral("/Settings.xml")));
            QVERIFY(!QFileInfo::exists(newRoot + QStringLiteral("/Builds/Second.xml")
                                       + QLatin1String(pob::kMigrationTempSuffix)));
            QVERIFY(!QFileInfo::exists(newRoot + QLatin1Char('/') + QLatin1String(pob::kMigrationMarkerName)));

            // Next start is now skipped.
            QCOMPARE(pob::migrateUserData(oldRoot, newRoot).status, pob::MigrationResult::Status::Skipped);
        }

        // Subcase B: deterministic mid-copy interruption after first file -> retry completes.
        {
            QTemporaryDir tmp;
            QVERIFY(tmp.isValid());
            const QString oldRoot = tmp.path() + QStringLiteral("/OldDocs/Path of Building");
            const QString newRoot = tmp.path() + QStringLiteral("/NewAppData/Path of Building");

            QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/A.xml"), "<a/>"));
            QVERIFY(writeBytes(oldRoot + QStringLiteral("/Builds/B.xml"), "<b/>"));
            QVERIFY(writeBytes(oldRoot + QStringLiteral("/Settings.xml"), "<PathOfBuilding><Misc/></PathOfBuilding>"));

            int seen = 0;
            pob::MigrationOptions interruptAfterFirst;
            interruptAfterFirst.beforeCopyFile = [&seen](const QString&, QString& err) {
                if (++seen > 1) {
                    err = QStringLiteral("simulated interruption");
                    return false;
                }
                return true;
            };

            const pob::MigrationResult r1 = pob::migrateUserData(oldRoot, newRoot, interruptAfterFirst);
            QCOMPARE(r1.status, pob::MigrationResult::Status::Incomplete);
            QCOMPARE(r1.filesCopied, 1);
            QVERIFY(QFileInfo::exists(newRoot + QLatin1Char('/') + QLatin1String(pob::kMigrationMarkerName)));

            const pob::MigrationResult r2 = pob::migrateUserData(oldRoot, newRoot);
            QCOMPARE(r2.status, pob::MigrationResult::Status::Migrated);
            QCOMPARE(r2.filesCopied, 2);
            QCOMPARE(r2.filesSkippedExisting, 1);
            QVERIFY(!QFileInfo::exists(newRoot + QLatin1Char('/') + QLatin1String(pob::kMigrationMarkerName)));
        }
    }

    void skipWhenEnvOverrideOrDevMode() {
        QTemporaryDir tmp;
        QVERIFY(tmp.isValid());

        // Packaged layout: stamped manifest (branch + platform) + installed.cfg
        const QString pkgRoot = tmp.path() + QStringLiteral("/pkg");
        const QString pkgSrc = pkgRoot + QStringLiteral("/src");
        const QString pkgRt = pkgRoot + QStringLiteral("/runtime");
        QVERIFY(QDir().mkpath(pkgSrc));
        QVERIFY(QDir().mkpath(pkgRt));
        QVERIFY(writeBytes(pkgRoot + QStringLiteral("/manifest.xml"),
                           "<PoBVersion><Version number=\"2.69.1\" branch=\"release\" platform=\"win32\" /></PoBVersion>"));
        QVERIFY(writeBytes(pkgSrc + QStringLiteral("/installed.cfg"), "qt\n"));

        // Eligible for normal packaged start
        QVERIFY(pob::shouldRunStartupMigration(pkgSrc, pkgRt, /*devMode=*/false, QString()));
        // Skipped when POB_USER_DIR is set
        QVERIFY(!pob::shouldRunStartupMigration(pkgSrc, pkgRt, /*devMode=*/false, tmp.path()));
        // Skipped when --dev / POB_DEV_MODE=1
        QVERIFY(!pob::shouldRunStartupMigration(pkgSrc, pkgRt, /*devMode=*/true, QString()));

        // Source-checkout layout: manifest with NO branch/platform
        const QString repoRoot = tmp.path() + QStringLiteral("/repo");
        const QString repoSrc = repoRoot + QStringLiteral("/src");
        const QString repoRt = repoRoot + QStringLiteral("/runtime");
        QVERIFY(QDir().mkpath(repoSrc));
        QVERIFY(QDir().mkpath(repoRt));
        QVERIFY(writeBytes(repoRoot + QStringLiteral("/manifest.xml"),
                           "<PoBVersion><Version number=\"2.69.1\" /></PoBVersion>"));
        QVERIFY(!pob::shouldRunStartupMigration(repoSrc, repoRt, /*devMode=*/false, QString()));

        // Standalone non-installed layout: src == runtime and no installed.cfg
        const QString standDir = tmp.path() + QStringLiteral("/standalone");
        QVERIFY(QDir().mkpath(standDir));
        QVERIFY(!pob::shouldRunStartupMigration(standDir, standDir, /*devMode=*/false, QString()));
    }
};

QTEST_MAIN(TestUserDataMigration)
#include "test_user_data_migration.moc"
