/*
 * Deskflow -- mouse and keyboard sharing utility
 * SPDX-FileCopyrightText: (C) 2026 Kabir Thakur
 * SPDX-License-Identifier: GPL-2.0-only WITH LicenseRef-OpenSSL-Exception
 */

#include <QTemporaryDir>
#include <QTest>

class DeskControlTests : public QObject
{
  Q_OBJECT
private Q_SLOTS:
  void parse_validStatus_readsEveryField();
  void parse_otherOutput_isIgnored();
  void missingHelper_showsNotRunning();
  void helper_statusUpdatesMenu();
  void helper_receivesCommands();
  void helper_stopClosesInput();
  void helper_restartsAfterExit();

private:
  QString writeHelper(const QString &name, const QByteArray &body) const;

  QTemporaryDir m_dir;
};
