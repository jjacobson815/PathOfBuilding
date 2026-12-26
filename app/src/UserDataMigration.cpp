#include "UserDataMigration.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QRegularExpression>
#include <QXmlStreamReader>

#ifdef Q_OS_WIN
#include <windows.h>
#else
#include <dirent.h>
#endif

namespace pob {

namespace {

constexpr Qt::CaseSensitivity kPathCase =
#ifdef Q_OS_WIN
    Qt::CaseInsensitive;
#else
    Qt::CaseSensitive;
#endif

QString normalizePath(const QString& raw) {
    QString p = QDir::fromNativeSeparators(raw.trimmed());
    if (p.isEmpty()) return p;
    // Preserve leading UNC double slash if present; collapse inner duplicates.
    const bool unc = p.startsWith(QLatin1String("//"));
    while (p.contains(QLatin1String("//"))) {
        p.replace(QLatin1String("//"), QLatin1String("/"));
    }
    if (unc) p.prepend(QLatin1Char('/'));
    while (p.size() > 1 && p.endsWith(QLatin1Char('/'))
           && !(p.size() == 3 && p[1] == QLatin1Char(':'))) {
        p.chop(1);
    }
    return p;
}

bool pathsEqual(const QString& a, const QString& b) {
    const QString na = normalizePath(a);
    const QString nb = normalizePath(b);
    if (na.compare(nb, kPathCase) == 0) return true;
    const QString ca = QFileInfo(na).canonicalFilePath();
    const QString cb = QFileInfo(nb).canonicalFilePath();
    return !ca.isEmpty() && !cb.isEmpty() && ca.compare(cb, kPathCase) == 0;
}

bool isDirectoryReadable(const QString& dirPath) {
#ifdef Q_OS_WIN
    const QString pattern = QDir::toNativeSeparators(normalizePath(dirPath)) + QStringLiteral("\\*");
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW(reinterpret_cast<const wchar_t*>(pattern.utf16()), &fd);
    if (h == INVALID_HANDLE_VALUE) {
        const DWORD err = GetLastError();
        return err == ERROR_FILE_NOT_FOUND || err == ERROR_NO_MORE_FILES;
    }
    FindClose(h);
    return true;
#else
    DIR* d = opendir(QFile::encodeName(dirPath).constData());
    if (!d) return false;
    closedir(d);
    return true;
#endif
}

bool isTempFileName(const QString& name) {
    return name.endsWith(QLatin1String(kMigrationTempSuffix), kPathCase);
}

bool hasSettingsFile(const QString& root) {
    return QFileInfo::exists(root + QStringLiteral("/Settings.xml"));
}

// Recursively checks whether `dirPath` contains at least one regular file
// (excluding temporary migration scratch files). Sets `unreadableFound` if a
// directory cannot be opened for listing.
bool dirHasAnyFiles(const QString& dirPath, bool* unreadableFound = nullptr) {
    if (!QDir(dirPath).exists()) return false;
    if (!isDirectoryReadable(dirPath)) {
        if (unreadableFound) *unreadableFound = true;
        return false;
    }
    const QDir dir(dirPath);
    const QFileInfoList entries = dir.entryInfoList(
        QDir::Files | QDir::Dirs | QDir::Hidden | QDir::NoDotAndDotDot,
        QDir::Name);
    for (const QFileInfo& fi : entries) {
        if (fi.isSymLink()) continue;
        if (fi.isFile()) {
            if (!isTempFileName(fi.fileName())) return true;
        } else if (fi.isDir()) {
            if (dirHasAnyFiles(fi.absoluteFilePath(), unreadableFound)) return true;
        }
    }
    return false;
}

bool hasAnyBuildFiles(const QString& root, bool* unreadableFound = nullptr) {
    return dirHasAnyFiles(root + QStringLiteral("/Builds"), unreadableFound);
}

QString xmlUnescape(QString s) {
    s.replace(QLatin1String("&quot;"), QLatin1String("\""));
    s.replace(QLatin1String("&apos;"), QLatin1String("'"));
    s.replace(QLatin1String("&lt;"), QLatin1String("<"));
    s.replace(QLatin1String("&gt;"), QLatin1String(">"));
    s.replace(QLatin1String("&amp;"), QLatin1String("&"));
    return s;
}

QString xmlEscapeAttr(QString s) {
    s.replace(QLatin1String("&"), QLatin1String("&amp;"));
    s.replace(QLatin1String("\""), QLatin1String("&quot;"));
    s.replace(QLatin1String("<"), QLatin1String("&lt;"));
    s.replace(QLatin1String(">"), QLatin1String("&gt;"));
    return s;
}

// Rewrites `rawAttrValue` if it equals `matchPrefix` or is strictly beneath it
// (separated by '/'). Returns true and populates `escapedOut` when rewritten.
bool rewritePathAttrValue(const QString& rawEscapedVal,
                          const QString& matchPrefixNorm,
                          const QString& replacePrefixNorm,
                          bool ensureTrailingSlash,
                          QString& escapedOut) {
    const QString unescaped = xmlUnescape(rawEscapedVal);
    const QString norm = normalizePath(unescaped);
    if (norm.isEmpty() || matchPrefixNorm.isEmpty()) return false;

    const bool exact = (norm.compare(matchPrefixNorm, kPathCase) == 0);
    const bool under = !exact
        && norm.size() > matchPrefixNorm.size()
        && norm.startsWith(matchPrefixNorm, kPathCase)
        && norm[matchPrefixNorm.size()] == QLatin1Char('/');
    if (!exact && !under) return false;

    const QString suffix = norm.mid(matchPrefixNorm.size());
    QString rewritten = replacePrefixNorm + suffix;
    if (ensureTrailingSlash && !rewritten.endsWith(QLatin1Char('/'))) {
        rewritten.append(QLatin1Char('/'));
    }
    escapedOut = xmlEscapeAttr(rewritten);
    return true;
}

bool writeFileAtomicNoOverwrite(const QString& dstPath,
                                const QByteArray& bytes,
                                QString& errOut) {
    if (QFileInfo::exists(dstPath)) return true;

    const QString parentDir = QFileInfo(dstPath).absolutePath();
    if (!QDir().mkpath(parentDir)) {
        errOut = QStringLiteral("could not create folder: ") + parentDir;
        return false;
    }

    const QString tmpPath = dstPath + QLatin1String(kMigrationTempSuffix);
    if (QFileInfo::exists(tmpPath)) {
        QFile::remove(tmpPath);
    }

    QFile out(tmpPath);
    if (!out.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        errOut = out.errorString();
        return false;
    }

    qint64 writtenTotal = 0;
    while (writtenTotal < bytes.size()) {
        const qint64 n = out.write(bytes.constData() + writtenTotal, bytes.size() - writtenTotal);
        if (n < 0) {
            errOut = out.errorString();
            out.close();
            QFile::remove(tmpPath);
            return false;
        }
        writtenTotal += n;
    }
    if (!out.flush() || out.error() != QFileDevice::NoError) {
        errOut = out.errorString();
        out.close();
        QFile::remove(tmpPath);
        return false;
    }
    out.close();

    if (QFileInfo::exists(dstPath)) {
        QFile::remove(tmpPath);
        return true;
    }
    if (!QFile::rename(tmpPath, dstPath)) {
        errOut = QStringLiteral("could not finalize copied file: ") + dstPath;
        QFile::remove(tmpPath);
        return false;
    }
    return true;
}

enum class CopyFileOutcome { Copied, SkippedExisting, Failed };

CopyFileOutcome copyFileAtomicNoOverwrite(const QString& srcPath,
                                          const QString& dstPath,
                                          const QString& relPath,
                                          const MigrationOptions& opts,
                                          QString& errOut) {
    if (QFileInfo::exists(dstPath)) {
        return CopyFileOutcome::SkippedExisting;
    }
    if (opts.beforeCopyFile) {
        QString hookErr;
        if (!opts.beforeCopyFile(relPath, hookErr)) {
            errOut = hookErr.isEmpty() ? QStringLiteral("copy interrupted") : hookErr;
            return CopyFileOutcome::Failed;
        }
    }

    QFile in(srcPath);
    if (!in.open(QIODevice::ReadOnly)) {
        errOut = in.errorString();
        return CopyFileOutcome::Failed;
    }

    const QString parentDir = QFileInfo(dstPath).absolutePath();
    if (!QDir().mkpath(parentDir)) {
        errOut = QStringLiteral("could not create folder: ") + parentDir;
        return CopyFileOutcome::Failed;
    }

    const QString tmpPath = dstPath + QLatin1String(kMigrationTempSuffix);
    if (QFileInfo::exists(tmpPath)) {
        QFile::remove(tmpPath);
    }

    QFile out(tmpPath);
    if (!out.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        errOut = out.errorString();
        return CopyFileOutcome::Failed;
    }

    char buf[65536];
    while (!in.atEnd()) {
        const qint64 nRead = in.read(buf, sizeof(buf));
        if (nRead < 0) {
            errOut = in.errorString();
            out.close();
            QFile::remove(tmpPath);
            return CopyFileOutcome::Failed;
        }
        if (nRead == 0) break;
        qint64 off = 0;
        while (off < nRead) {
            const qint64 nWritten = out.write(buf + off, nRead - off);
            if (nWritten < 0) {
                errOut = out.errorString();
                out.close();
                QFile::remove(tmpPath);
                return CopyFileOutcome::Failed;
            }
            off += nWritten;
        }
    }
    if (in.error() != QFileDevice::NoError) {
        errOut = in.errorString();
        out.close();
        QFile::remove(tmpPath);
        return CopyFileOutcome::Failed;
    }
    if (!out.flush() || out.error() != QFileDevice::NoError) {
        errOut = out.errorString();
        out.close();
        QFile::remove(tmpPath);
        return CopyFileOutcome::Failed;
    }
    out.close();
    in.close();

    if (QFileInfo::exists(dstPath)) {
        QFile::remove(tmpPath);
        return CopyFileOutcome::SkippedExisting;
    }
    if (!QFile::rename(tmpPath, dstPath)) {
        errOut = QStringLiteral("could not finalize copied file: ") + dstPath;
        QFile::remove(tmpPath);
        return CopyFileOutcome::Failed;
    }
    return CopyFileOutcome::Copied;
}

void cleanupStaleTempFiles(const QString& dirPath) {
    if (!QDir(dirPath).exists()) return;
    const QDir dir(dirPath);
    const QFileInfoList entries = dir.entryInfoList(
        QDir::Dirs | QDir::Files | QDir::Hidden | QDir::NoDotAndDotDot);
    for (const QFileInfo& fi : entries) {
        if (fi.isSymLink()) continue;
        if (fi.isFile() && isTempFileName(fi.fileName())) {
            QFile::remove(fi.absoluteFilePath());
        } else if (fi.isDir()) {
            cleanupStaleTempFiles(fi.absoluteFilePath());
        }
    }
}

QString buildIncompleteWarning(const QString& oldRoot,
                               const QString& newRoot,
                               const QStringList& failedItems) {
    const QString oldNative = QDir::toNativeSeparators(normalizePath(oldRoot));
    const QString newNative = QDir::toNativeSeparators(normalizePath(newRoot));
    QString msg =
        QStringLiteral("^7Path of Building could not finish copying your old builds and settings automatically.\n\n") +
        QStringLiteral("To copy them by hand, copy your files from:\n") +
        QStringLiteral("^8") + oldNative + QStringLiteral("\n") +
        QStringLiteral("^7to:\n") +
        QStringLiteral("^8") + newNative + QStringLiteral("\n\n") +
        QStringLiteral("^7Path of Building will try again the next time you start it.");
    if (!failedItems.isEmpty()) {
        QStringList shown = failedItems.mid(0, 3);
        if (failedItems.size() > 3) {
            shown.append(QStringLiteral("...and %1 more").arg(failedItems.size() - 3));
        }
        msg += QStringLiteral("\n\n^8Could not copy: ") + shown.join(QStringLiteral(", "));
    }
    return msg;
}

} // namespace

bool isDeveloperSourceTreeRun(const QString& srcDir, const QString& runtimeDir, bool devModeFlag) {
    if (devModeFlag) return true;

    const QString normSrc = normalizePath(srcDir);
    const QString normRt = normalizePath(runtimeDir);

    // Mirror src/Launch.lua:56-75: check manifest.xml in srcDir, else ../manifest.xml.
    // A manifest whose <Version> has neither `branch` nor `platform` is treated by
    // Launch.lua as a source checkout (devMode = true -> userPath = GetScriptPath()).
    QString manifestPath = normSrc + QStringLiteral("/manifest.xml");
    if (!QFileInfo::exists(manifestPath)) {
        manifestPath = QDir(normSrc).absoluteFilePath(QStringLiteral("../manifest.xml"));
    }
    if (QFileInfo::exists(manifestPath)) {
        QFile f(manifestPath);
        if (f.open(QIODevice::ReadOnly)) {
            QXmlStreamReader xr(&f);
            bool sawRoot = false;
            bool hasBranch = false;
            bool hasPlatform = false;
            while (!xr.atEnd()) {
                xr.readNext();
                if (xr.isStartElement()) {
                    if (!sawRoot) {
                        sawRoot = (xr.name() == QLatin1String("PoBVersion"));
                        if (!sawRoot) break;
                    } else if (xr.name() == QLatin1String("Version")) {
                        const auto attrs = xr.attributes();
                        hasBranch = attrs.hasAttribute(QLatin1String("branch"));
                        hasPlatform = attrs.hasAttribute(QLatin1String("platform"));
                        break;
                    }
                }
            }
            if (sawRoot && !hasBranch && !hasPlatform) {
                return true;
            }
        }
    }

    // Mirror src/Modules/Main.lua:90: standalone non-installed layout puts user data
    // in GetScriptPath() when GetScriptPath() == GetRuntimePath() and no installed.cfg.
    const bool installedCfg = QFileInfo::exists(normSrc + QStringLiteral("/installed.cfg"));
    if (!normSrc.isEmpty() && !normRt.isEmpty()
        && normSrc.compare(normRt, kPathCase) == 0 && !installedCfg) {
        return true;
    }

    return false;
}

bool shouldRunStartupMigration(const QString& srcDir, const QString& runtimeDir,
                               bool devModeFlag, const QString& userDirEnvOverride) {
    if (!userDirEnvOverride.trimmed().isEmpty()) return false;
    if (isDeveloperSourceTreeRun(srcDir, runtimeDir, devModeFlag)) return false;
    return true;
}

QByteArray rewriteSettingsXmlPaths(const QByteArray& rawXml,
                                   const QString& oldRoot,
                                   const QString& newRoot,
                                   bool* changedOut) {
    if (changedOut) *changedOut = false;
    const QString oldRootNorm = normalizePath(oldRoot);
    const QString newRootNorm = normalizePath(newRoot);
    if (oldRootNorm.isEmpty() || newRootNorm.isEmpty() || pathsEqual(oldRootNorm, newRootNorm)) {
        return rawXml;
    }

    QString text = QString::fromUtf8(rawXml);
    bool changed = false;

    // 1. Update <Misc ... buildPath="..."/> if it points at oldRoot (e.g.
    //    Documents/Path of Building/Builds/ or a subfolder of it). Leave any
    //    custom path outside oldRoot untouched.
    static const QRegularExpression miscTagRe(QStringLiteral("<Misc\\b[^>]*>"));
    static const QRegularExpression buildPathAttrRe(QStringLiteral("(\\bbuildPath\\s*=\\s*)([\"'])([^\"']*)\\2"));

    QRegularExpressionMatch miscMatch = miscTagRe.match(text);
    if (miscMatch.hasMatch()) {
        QString miscTag = miscMatch.captured(0);
        QRegularExpressionMatch bpMatch = buildPathAttrRe.match(miscTag);
        if (bpMatch.hasMatch()) {
            QString replacedVal;
            if (rewritePathAttrValue(bpMatch.captured(3), oldRootNorm, newRootNorm,
                                     /*ensureTrailingSlash=*/true, replacedVal)) {
                const QString replacement = bpMatch.captured(1) + bpMatch.captured(2)
                                          + replacedVal + bpMatch.captured(2);
                miscTag.replace(bpMatch.capturedStart(0), bpMatch.capturedLength(0), replacement);
                text.replace(miscMatch.capturedStart(0), miscMatch.capturedLength(0), miscTag);
                changed = true;
            }
        }
    }

    // 2. Also update <Mode mode="BUILD"><Arg string="..."/> when the saved
    //    last-open build path lives inside oldRoot/Builds/, so reopening and
    //    saving the last build writes into the new folder rather than Documents.
    const QString oldBuildsNorm = oldRootNorm + QStringLiteral("/Builds");
    const QString newBuildsNorm = newRootNorm + QStringLiteral("/Builds");
    static const QRegularExpression buildModeRe(
        QStringLiteral("<Mode\\b[^>]*\\bmode\\s*=\\s*[\"']BUILD[\"'][^>]*>.*?</Mode>"),
        QRegularExpression::DotMatchesEverythingOption);
    static const QRegularExpression argStrRe(QStringLiteral("(\\bstring\\s*=\\s*)([\"'])([^\"']*)\\2"));

    QRegularExpressionMatch modeMatch = buildModeRe.match(text);
    if (modeMatch.hasMatch()) {
        QString modeBlock = modeMatch.captured(0);
        QString rebuilt;
        int lastPos = 0;
        bool modeChanged = false;
        QRegularExpressionMatchIterator it = argStrRe.globalMatch(modeBlock);
        while (it.hasNext()) {
            const QRegularExpressionMatch m = it.next();
            QString replacedVal;
            if (rewritePathAttrValue(m.captured(3), oldBuildsNorm, newBuildsNorm,
                                     /*ensureTrailingSlash=*/false, replacedVal)) {
                rebuilt += modeBlock.mid(lastPos, m.capturedStart(0) - lastPos);
                rebuilt += m.captured(1) + m.captured(2) + replacedVal + m.captured(2);
                lastPos = m.capturedEnd(0);
                modeChanged = true;
            }
        }
        if (modeChanged) {
            rebuilt += modeBlock.mid(lastPos);
            text.replace(modeMatch.capturedStart(0), modeMatch.capturedLength(0), rebuilt);
            changed = true;
        }
    }

    if (changedOut) *changedOut = changed;
    return changed ? text.toUtf8() : rawXml;
}

MigrationResult migrateUserData(const QString& oldRootRaw,
                                const QString& newRootRaw,
                                const MigrationOptions& opts) {
    MigrationResult res;
    res.oldRoot = normalizePath(oldRootRaw);
    res.newRoot = normalizePath(newRootRaw);

    if (res.oldRoot.isEmpty() || res.newRoot.isEmpty() || pathsEqual(res.oldRoot, res.newRoot)) {
        res.status = MigrationResult::Status::Skipped;
        return res;
    }

    const QString markerPath = res.newRoot + QLatin1Char('/') + QLatin1String(kMigrationMarkerName);
    const bool resumingIncomplete = QFileInfo::exists(markerPath);
    const bool newHasData = hasSettingsFile(res.newRoot) || hasAnyBuildFiles(res.newRoot);
    if (!resumingIncomplete && newHasData) {
        res.status = MigrationResult::Status::Skipped;
        return res;
    }

    if (!QDir(res.oldRoot).exists()) {
        res.status = MigrationResult::Status::Skipped;
        return res;
    }

    bool oldUnreadableDir = false;
    const bool oldHasSettings = hasSettingsFile(res.oldRoot);
    const bool oldHasBuilds = hasAnyBuildFiles(res.oldRoot, &oldUnreadableDir);
    if (!oldHasSettings && !oldHasBuilds && !oldUnreadableDir) {
        res.status = MigrationResult::Status::Skipped;
        return res;
    }

    // Ensure destination root exists and place the in-progress marker BEFORE
    // copying anything so an interruption/crash never looks like a completed copy.
    if (!QDir().mkpath(res.newRoot)) {
        res.status = MigrationResult::Status::Incomplete;
        res.failedItems.append(QStringLiteral("destination folder could not be created"));
        res.warningMessage = buildIncompleteWarning(res.oldRoot, res.newRoot, res.failedItems);
        return res;
    }
    {
        QFile marker(markerPath);
        if (!marker.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            res.status = MigrationResult::Status::Incomplete;
            res.failedItems.append(QStringLiteral("could not write migration marker"));
            res.warningMessage = buildIncompleteWarning(res.oldRoot, res.newRoot, res.failedItems);
            return res;
        }
        marker.write("in-progress\n");
        marker.close();
    }

    // 1. Copy Builds/ recursively (subfolders included), never overwriting
    //    existing destination files and never modifying/deleting old files.
    const QString oldBuilds = res.oldRoot + QStringLiteral("/Builds");
    const QString newBuilds = res.newRoot + QStringLiteral("/Builds");
    if (QDir(oldBuilds).exists()) {
        std::function<void(const QString&, const QString&, const QString&)> walk;
        walk = [&](const QString& srcDirPath, const QString& dstDirPath, const QString& relPrefix) {
            if (!isDirectoryReadable(srcDirPath)) {
                res.failedItems.append(relPrefix + QStringLiteral(" (folder could not be read)"));
                return;
            }
            if (!QDir().mkpath(dstDirPath)) {
                res.failedItems.append(relPrefix + QStringLiteral(" (could not create folder)"));
                return;
            }
            const QDir srcDir(srcDirPath);
            const QFileInfoList entries = srcDir.entryInfoList(
                QDir::Dirs | QDir::Files | QDir::Hidden | QDir::NoDotAndDotDot,
                QDir::Name);
            for (const QFileInfo& fi : entries) {
                if (fi.isSymLink()) continue;
                const QString name = fi.fileName();
                if (isTempFileName(name)) continue;

                const QString childRel = relPrefix + QLatin1Char('/') + name;
                const QString childDst = dstDirPath + QLatin1Char('/') + name;
                if (fi.isDir()) {
                    walk(fi.absoluteFilePath(), childDst, childRel);
                } else if (fi.isFile()) {
                    QString err;
                    const CopyFileOutcome outcome = copyFileAtomicNoOverwrite(
                        fi.absoluteFilePath(), childDst, childRel, opts, err);
                    if (outcome == CopyFileOutcome::Copied) {
                        res.filesCopied++;
                    } else if (outcome == CopyFileOutcome::SkippedExisting) {
                        res.filesSkippedExisting++;
                    } else {
                        res.failedItems.append(childRel);
                    }
                }
            }
        };
        walk(oldBuilds, newBuilds, QStringLiteral("Builds"));
    }

    // 2. Copy Settings.xml (updating buildPath if it points into oldRoot),
    //    never overwriting an existing destination Settings.xml.
    const QString oldSettings = res.oldRoot + QStringLiteral("/Settings.xml");
    const QString newSettings = res.newRoot + QStringLiteral("/Settings.xml");
    if (oldHasSettings) {
        if (QFileInfo::exists(newSettings)) {
            res.filesSkippedExisting++;
        } else {
            bool hookAllowed = true;
            if (opts.beforeCopyFile) {
                QString hookErr;
                hookAllowed = opts.beforeCopyFile(QStringLiteral("Settings.xml"), hookErr);
            }
            if (!hookAllowed) {
                res.failedItems.append(QStringLiteral("Settings.xml"));
            } else {
                QFile in(oldSettings);
                if (!in.open(QIODevice::ReadOnly)) {
                    res.failedItems.append(QStringLiteral("Settings.xml"));
                } else {
                    const QByteArray raw = in.readAll();
                    const bool readOk = (in.error() == QFileDevice::NoError);
                    in.close();
                    if (!readOk) {
                        res.failedItems.append(QStringLiteral("Settings.xml"));
                    } else {
                        const QByteArray outBytes = rewriteSettingsXmlPaths(raw, res.oldRoot, res.newRoot);
                        QString writeErr;
                        if (writeFileAtomicNoOverwrite(newSettings, outBytes, writeErr)) {
                            res.filesCopied++;
                        } else {
                            res.failedItems.append(QStringLiteral("Settings.xml"));
                        }
                    }
                }
            }
        }
    }

    cleanupStaleTempFiles(res.newRoot);

    if (res.failedItems.isEmpty()) {
        QFile::remove(markerPath);
        res.status = MigrationResult::Status::Migrated;
    } else {
        // Keep the in-progress marker on disk so the next start retries.
        res.status = MigrationResult::Status::Incomplete;
        res.warningMessage = buildIncompleteWarning(res.oldRoot, res.newRoot, res.failedItems);
    }

    return res;
}

} // namespace pob
