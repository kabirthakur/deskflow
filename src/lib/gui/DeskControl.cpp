/*
 * Deskflow -- mouse and keyboard sharing utility
 * SPDX-FileCopyrightText: (C) 2026 Kabir Thakur
 * SPDX-License-Identifier: GPL-2.0-only WITH LicenseRef-OpenSSL-Exception
 */

#include "DeskControl.h"

#include <QAction>
#include <QClipboard>
#include <QDebug>
#include <QDesktopServices>
#include <QDir>
#include <QFileInfo>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QUrl>

#include <algorithm>

namespace deskflow::gui {

namespace {

const auto kStatusPrefix = QByteArrayLiteral("status ");
constexpr int kFirstRestartDelayMs = 1'000;
constexpr int kMaxRestartDelayMs = 60'000;
constexpr int kStableUptimeMs = 30'000;
constexpr int kExitTimeoutMs = 2'000;
constexpr qsizetype kMaxLineBytes = 64 * 1024;

} // namespace

DeskControl::DeskControl(const QString &program, QObject *parent)
    : QObject(parent),
      m_program{program},
      m_restartDelay{kFirstRestartDelayMs}
{
  auto makeAction = [this] {
    auto *action = new QAction(this);
    // Stop macOS from moving items into the application menu based on their text.
    action->setMenuRole(QAction::NoRole);
    m_actions.append(action);
    return action;
  };
  auto addSeparator = [&makeAction] { makeAction()->setSeparator(true); };

  m_actionState = makeAction();
  m_actionState->setEnabled(false);
  m_actionProblem = makeAction();
  m_actionProblem->setEnabled(false);
  m_actionPersonal = makeAction();
  m_actionPersonal->setCheckable(true);
  m_actionWork = makeAction();
  m_actionWork->setCheckable(true);
  addSeparator();
  m_actionArrange = makeAction();
  m_actionPair = makeAction();
  m_actionPhone = makeAction();
  m_actionLog = makeAction();

  // The check mark follows what the helper reports, not the click.
  connect(m_actionPersonal, &QAction::triggered, this, [this] {
    updateActions();
    send("personal");
  });
  connect(m_actionWork, &QAction::triggered, this, [this] {
    updateActions();
    send("work");
  });
  connect(m_actionArrange, &QAction::triggered, this, [this] { send("arrange"); });
  connect(m_actionPair, &QAction::triggered, this, [this] { send("pair"); });
  connect(m_actionPhone, &QAction::triggered, this, &DeskControl::copyPhoneLink);
  connect(m_actionLog, &QAction::triggered, this, &DeskControl::openLog);

  m_restartTimer.setSingleShot(true);
  connect(&m_restartTimer, &QTimer::timeout, this, &DeskControl::start);

  m_process.setStandardErrorFile(QProcess::nullDevice());
  connect(&m_process, &QProcess::readyReadStandardOutput, this, &DeskControl::readOutput);
  connect(&m_process, &QProcess::finished, this, &DeskControl::processEnded);
  connect(&m_process, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
    // Crashes also emit finished(); a failed start does not.
    if (error == QProcess::FailedToStart)
      processEnded();
  });

  retranslate();
}

DeskControl::~DeskControl()
{
  stop();
}

void DeskControl::start()
{
  m_wanted = true;
  m_restartTimer.stop();
  if (m_process.state() != QProcess::NotRunning)
    return;

  if (!QFileInfo(m_program).isExecutable()) {
    qWarning().noquote() << "desk control helper is missing:" << m_program;
    updateActions();
    return;
  }

  m_buffer.clear();
  m_uptime.start();
  m_process.start(m_program, {QStringLiteral("--embedded")});
}

void DeskControl::stop()
{
  m_wanted = false;
  m_restartTimer.stop();
  if (m_process.state() == QProcess::NotRunning)
    return;

  m_process.closeWriteChannel();
  if (m_process.waitForFinished(kExitTimeoutMs))
    return;

  m_process.terminate();
  if (m_process.waitForFinished(kExitTimeoutMs))
    return;

  m_process.kill();
  m_process.waitForFinished(kExitTimeoutMs);
}

void DeskControl::retranslate()
{
  m_actionPersonal->setText(tr("Switch Monitor to Personal Mac (⌃⌥⌘1)"));
  m_actionWork->setText(tr("Switch Monitor to Work Mac (⌃⌥⌘2)"));
  m_actionArrange->setText(tr("Arrange Displays…"));
  m_actionPair->setText(tr("Pair Monitor…"));
  m_actionPhone->setText(tr("Copy Phone Control Link"));
  m_actionLog->setText(tr("Open Desk Control Log"));
  updateActions();
}

bool DeskControl::parseStatusLine(const QByteArray &line, Status &status)
{
  if (!line.startsWith(kStatusPrefix))
    return false;

  const auto document = QJsonDocument::fromJson(line.mid(kStatusPrefix.size()));
  if (!document.isObject())
    return false;

  const auto object = document.object();
  status.side = object.value(QLatin1String("side")).toString();
  status.panel = object.value(QLatin1String("panel")).toString();
  status.linked = object.value(QLatin1String("linked")).toBool();
  status.display = object.value(QLatin1String("display")).toString();
  status.paired = object.value(QLatin1String("paired")).toBool();
  status.busy = object.value(QLatin1String("busy")).toBool();
  status.activity = object.value(QLatin1String("activity")).toString();
  status.problem = object.value(QLatin1String("problem")).toString();
  status.phoneUrl = object.value(QLatin1String("phoneURL")).toString();
  return true;
}

void DeskControl::send(const QByteArray &command)
{
  if (!isRunning()) {
    qWarning() << "desk control is not running, ignoring command:" << command;
    return;
  }
  m_process.write(command + '\n');
}

void DeskControl::readOutput()
{
  m_buffer.append(m_process.readAllStandardOutput());

  bool changed = false;
  for (auto end = m_buffer.indexOf('\n'); end >= 0; end = m_buffer.indexOf('\n')) {
    const auto line = m_buffer.left(end);
    m_buffer.remove(0, end + 1);
    changed = parseStatusLine(line, m_status) || changed;
  }

  if (m_buffer.size() > kMaxLineBytes)
    m_buffer.clear();

  if (changed) {
    updateActions();
    Q_EMIT statusChanged();
  }
}

void DeskControl::processEnded()
{
  m_status = {};
  updateActions();
  Q_EMIT statusChanged();

  if (!m_wanted)
    return;

  // Back off while it keeps failing, so a broken helper does not spin.
  if (m_uptime.isValid() && m_uptime.elapsed() >= kStableUptimeMs)
    m_restartDelay = kFirstRestartDelayMs;

  qWarning() << "desk control stopped, restarting in" << m_restartDelay << "ms";
  m_restartTimer.start(m_restartDelay);
  m_restartDelay = std::min(m_restartDelay * 2, kMaxRestartDelayMs);
}

void DeskControl::updateActions()
{
  const bool ready = isRunning() && !m_status.side.isEmpty();
  const auto macName = [](const QString &side) {
    if (side == QLatin1String("personal"))
      return tr("Personal Mac");
    if (side == QLatin1String("work"))
      return tr("Work Mac");
    return tr("unknown");
  };

  if (ready) {
    const auto link = m_status.linked ? tr("other Mac connected") : tr("other Mac offline");
    //: %1 is the Mac the monitor is showing, %2 is the connection state
    m_actionState->setText(tr("Monitor: %1 · %2").arg(macName(m_status.panel), link));
    m_actionState->setToolTip(m_status.display);
  } else {
    m_actionState->setText(tr("Desk control is not running"));
    m_actionState->setToolTip(QString());
  }

  auto problem = m_status.activity;
  if (problem.isEmpty() && !m_status.problem.isEmpty())
    problem = QStringLiteral("⚠ %1").arg(m_status.problem);
  m_actionProblem->setText(problem);
  m_actionProblem->setVisible(ready && !problem.isEmpty());

  m_actionPersonal->setChecked(ready && m_status.panel == QLatin1String("personal"));
  m_actionWork->setChecked(ready && m_status.panel == QLatin1String("work"));

  for (auto *action : {m_actionPersonal, m_actionWork, m_actionPair})
    action->setEnabled(ready && !m_status.busy);
  m_actionArrange->setEnabled(ready);
  m_actionPhone->setVisible(ready && !m_status.phoneUrl.isEmpty());
}

void DeskControl::copyPhoneLink()
{
  if (m_status.phoneUrl.isEmpty())
    return;
  QGuiApplication::clipboard()->setText(m_status.phoneUrl);
  Q_EMIT phoneLinkCopied();
}

void DeskControl::openLog() const
{
  const auto path = QDir::home().absoluteFilePath(QStringLiteral(".deskbridge/deskbridge.log"));
  QDesktopServices::openUrl(QUrl::fromLocalFile(path));
}

} // namespace deskflow::gui
