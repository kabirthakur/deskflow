/*
 * Deskflow -- mouse and keyboard sharing utility
 * SPDX-FileCopyrightText: (C) 2026 Kabir Thakur
 * SPDX-License-Identifier: GPL-2.0-only WITH LicenseRef-OpenSSL-Exception
 */

#pragma once

#include <QElapsedTimer>
#include <QList>
#include <QObject>
#include <QProcess>
#include <QString>
#include <QTimer>

class QAction;

namespace deskflow::gui {

/**
 * @brief Desk control (shared monitor switching) as part of Deskflow.
 *
 * The macOS display and monitor work runs in a headless helper bundled inside
 * Deskflow.app, much like deskflow-core. This class owns that process and the
 * menu items for it, so the user only ever sees Deskflow.
 *
 * Protocol: the helper writes one "status {json}" line to stdout per change and
 * reads one command word per line from stdin. Closing stdin tells it to exit,
 * which also happens by itself if Deskflow dies.
 */
class DeskControl : public QObject
{
  Q_OBJECT

public:
  struct Status
  {
    QString side;     //!< "personal" or "work": the Mac Deskflow is running on
    QString panel;    //!< Which Mac the shared monitor was last switched to
    bool linked = false;
    QString display;  //!< Whether the shared monitor is on this Mac's desktop
    bool paired = false;
    bool busy = false;
    QString activity;
    QString problem;
    QString phoneUrl; //!< Contains a secret; never log it
  };

  explicit DeskControl(const QString &program, QObject *parent = nullptr);
  ~DeskControl() override;

  /**
   * @brief Menu items, including separators, in display order.
   */
  [[nodiscard]] QList<QAction *> actions() const
  {
    return m_actions;
  }

  [[nodiscard]] const Status &status() const
  {
    return m_status;
  }

  [[nodiscard]] bool isRunning() const
  {
    return m_process.state() == QProcess::Running;
  }

  void start();
  void stop();
  void retranslate();

  static bool parseStatusLine(const QByteArray &line, Status &status);

Q_SIGNALS:
  void statusChanged();
  void phoneLinkCopied();

private:
  void send(const QByteArray &command);
  void readOutput();
  void processEnded();
  void updateActions();
  void copyPhoneLink();
  void openLog() const;

  QString m_program;
  QProcess m_process;
  QTimer m_restartTimer;
  QElapsedTimer m_uptime;
  Status m_status;
  QByteArray m_buffer;
  int m_restartDelay;
  bool m_wanted = false;

  QList<QAction *> m_actions;
  QAction *m_actionState = nullptr;
  QAction *m_actionProblem = nullptr;
  QAction *m_actionPersonal = nullptr;
  QAction *m_actionWork = nullptr;
  QAction *m_actionArrange = nullptr;
  QAction *m_actionPair = nullptr;
  QAction *m_actionPhone = nullptr;
  QAction *m_actionLog = nullptr;
};

} // namespace deskflow::gui
