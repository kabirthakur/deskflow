/*
 * Deskflow -- mouse and keyboard sharing utility
 * SPDX-FileCopyrightText: (C) 2026 Kabir Thakur
 * SPDX-License-Identifier: GPL-2.0-only WITH LicenseRef-OpenSSL-Exception
 */

#include "DeskControlTests.h"

#include "gui/DeskControl.h"

#include <QAction>
#include <QFile>
#include <QSignalSpy>

using deskflow::gui::DeskControl;

namespace {

const auto kStatusLine = QByteArrayLiteral(
    R"(status {"side":"work","panel":"personal","linked":true,"display":"disconnected here","paired":true,)"
    R"("busy":false,"problem":"example","phoneURL":"https://example.local/"})"
);

QByteArray readFile(const QString &path)
{
  QFile file(path);
  return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray();
}

QAction *actionContaining(const DeskControl &control, const QString &text)
{
  for (auto *action : control.actions()) {
    if (action->text().contains(text))
      return action;
  }
  return nullptr;
}

} // namespace

QString DeskControlTests::writeHelper(const QString &name, const QByteArray &body) const
{
  const auto path = m_dir.filePath(name);
  QFile file(path);
  if (!file.open(QIODevice::WriteOnly))
    return {};
  file.write("#!/bin/sh\n" + body);
  file.close();
  file.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
  return path;
}

void DeskControlTests::parse_validStatus_readsEveryField()
{
  DeskControl::Status status;
  QVERIFY(DeskControl::parseStatusLine(kStatusLine, status));
  QCOMPARE(status.side, QStringLiteral("work"));
  QCOMPARE(status.panel, QStringLiteral("personal"));
  QVERIFY(status.linked);
  QVERIFY(status.paired);
  QVERIFY(!status.busy);
  QCOMPARE(status.display, QStringLiteral("disconnected here"));
  QCOMPARE(status.problem, QStringLiteral("example"));
  QCOMPARE(status.phoneUrl, QStringLiteral("https://example.local/"));
}

void DeskControlTests::parse_otherOutput_isIgnored()
{
  DeskControl::Status status;
  QVERIFY(!DeskControl::parseStatusLine("hello", status));
  QVERIFY(!DeskControl::parseStatusLine("status not-json", status));
  QVERIFY(status.side.isEmpty());
}

void DeskControlTests::missingHelper_showsNotRunning()
{
  DeskControl control(m_dir.filePath("does-not-exist"));
  control.start();
  QVERIFY(!control.isRunning());
  const auto *state = actionContaining(control, "not running");
  QVERIFY(state);
  const auto *personal = actionContaining(control, "Personal Mac (");
  QVERIFY(personal);
  QVERIFY(!personal->isEnabled());
}

void DeskControlTests::helper_statusUpdatesMenu()
{
  const auto path = writeHelper("status.sh", "printf '%s\\n' '" + kStatusLine + "'\ncat >/dev/null\n");
  DeskControl control(path);
  QSignalSpy spy(&control, &DeskControl::statusChanged);
  control.start();
  QVERIFY(spy.wait());

  QVERIFY(actionContaining(control, "Monitor: Personal Mac"));
  QVERIFY(actionContaining(control, "other Mac connected"));
  QVERIFY(actionContaining(control, "example")->isVisible());
  QVERIFY(actionContaining(control, "Personal Mac (")->isChecked());
  QVERIFY(!actionContaining(control, "Work Mac (")->isChecked());
  QVERIFY(actionContaining(control, "Phone Control")->isVisible());
}

void DeskControlTests::helper_receivesCommands()
{
  const auto received = m_dir.filePath("received");
  const auto body = "printf '%s\\n' '" + kStatusLine +
                    "'\nwhile read -r line; do echo \"$line\" >> '" + received.toUtf8() + "'; done\n";
  DeskControl control(writeHelper("commands.sh", body));
  QSignalSpy spy(&control, &DeskControl::statusChanged);
  control.start();
  QVERIFY(spy.wait());

  actionContaining(control, "Work Mac (")->trigger();
  // Clicking must not move the check mark before the helper confirms it.
  QVERIFY(!actionContaining(control, "Work Mac (")->isChecked());
  actionContaining(control, "Arrange")->trigger();
  actionContaining(control, "Pair")->trigger();
  QTRY_COMPARE(readFile(received), QByteArrayLiteral("work\narrange\npair\n"));
}

void DeskControlTests::helper_stopClosesInput()
{
  const auto marker = m_dir.filePath("clean-exit");
  const auto body = "printf '%s\\n' '" + kStatusLine + "'\ncat >/dev/null\ntouch '" + marker.toUtf8() + "'\n";
  DeskControl control(writeHelper("stop.sh", body));
  QSignalSpy spy(&control, &DeskControl::statusChanged);
  control.start();
  QVERIFY(spy.wait());

  control.stop();
  QVERIFY(!control.isRunning());
  QVERIFY(QFile::exists(marker));
}

void DeskControlTests::helper_restartsAfterExit()
{
  const auto runs = m_dir.filePath("runs");
  DeskControl control(writeHelper("crash.sh", "echo run >> '" + runs.toUtf8() + "'\nexit 1\n"));
  control.start();
  QTRY_VERIFY_WITH_TIMEOUT(readFile(runs).count('\n') >= 2, 5000);
  control.stop();
  const auto count = readFile(runs).count('\n');
  QTest::qWait(2500);
  QCOMPARE(readFile(runs).count('\n'), count);
}

QTEST_MAIN(DeskControlTests)
