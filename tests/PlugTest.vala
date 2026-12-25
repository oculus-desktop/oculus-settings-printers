/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/*
 * The page against the print server of FakeCups.vala, with a private bus standing in for the system bus and a
 * recording cups-pk-helper on it. No real printer, print server or bus is reached.
 */

/* "Method arguments" of every cups-pk-helper call */
GenericArray<string> calls;
Mutex calls_lock;
DBusConnection server;

DBusMessage? serve (DBusConnection connection, owned DBusMessage message, bool incoming) {
    if (!incoming || message.get_message_type () != DBusMessageType.METHOD_CALL) {
        return message;
    }

    var reply = new DBusMessage.method_reply (message);
    if (message.get_interface () == "org.opensuse.CupsPkHelper.Mechanism") {
        var body = message.get_body ();
        calls_lock.lock ();
        calls.add ("%s %s".printf (message.get_member (), body == null ? "" : body.print (false)));
        calls_lock.unlock ();
        reply.set_body (new Variant ("(s)", ""));
    } else if (message.get_interface () == "org.freedesktop.DBus.Properties") {
        reply.set_body (new Variant.tuple ({ new Variant.array (new VariantType ("{sv}"), {}) }));
    }

    try {
        connection.send_message (reply, DBusSendMessageFlags.NONE, null);
    } catch (Error e) {
        warning ("%s", e.message);
    }

    return null;
}

string[] taken () {
    calls_lock.lock ();
    string[] result = {};
    foreach (unowned var call in calls.data) {
        result += call;
    }

    calls.remove_range (0, calls.length);
    calls_lock.unlock ();
    return result;
}

void settle (uint milliseconds = 300) {
    var loop = new MainLoop ();
    Timeout.add (milliseconds, () => {
        loop.quit ();
        return Source.REMOVE;
    });
    loop.run ();
}

void collect (Gtk.Widget widget, Type type, GenericArray<Gtk.Widget> found) {
    if (widget.get_type ().is_a (type)) {
        found.add (widget);
    }

    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, type, found);
    }
}

GenericArray<Gtk.Widget> all (Gtk.Widget root, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (root, type, found);
    return found;
}

bool says (Gtk.Widget root, string text) {
    var labels = all (root, typeof (Gtk.Label));
    foreach (var label in labels.data) {
        if (((Gtk.Label) label).label == text) {
            return true;
        }
    }

    return false;
}

Gtk.Widget page_widget;
Gtk.Window window;

Printers.PrinterRow row () {
    var rows = all (page_widget, typeof (Printers.PrinterRow));
    assert (rows.length == 1);
    return (Printers.PrinterRow) rows[0];
}

void emit (string name, Variant parameters) {
    try {
        server.emit_signal (null, "/org/cups/cupsd/Notifier", "org.cups.cupsd.Notifier", name, parameters);
    } catch (Error e) {
        error ("%s", e.message);
    }

    settle ();
}

Variant printer_event (string printer, string reasons) {
    return new Variant ("(sssusb)", "", "", printer, 3u, reasons, true);
}

void test_listing () {
    assert (says (row (), "Office Laser"));
    assert (says (row (), "Ready"));
    var printer = row ().printer;
    assert (printer.is_default);
    assert (printer.location == "Room 4");
    assert (printer.make_and_model == "Acme 3000");
    assert (printer.is_enabled && !printer.is_offline && !printer.is_shared);
}

void test_supplies () {
    var levels = row ().printer.get_color_levels ();
    assert (levels.size == 2);
    /* Cyan goes before black, as on the cartridges */
    assert (levels[0].name == "Cyan" && levels[0].level == 90);
    assert (levels[1].name == "Black" && levels[1].level == 40 && levels[1].level_max == 100);
    assert (all (row ().page, typeof (Gtk.LevelBar)).length == 2);
}

void test_page_setup () {
    var printer = row ().printer;
    var pages = new Gee.TreeSet<int> ();
    assert (printer.get_pages_per_sheet (pages) == 2 && pages.size == 3);
    var sides = new Gee.TreeSet<string> ();
    assert (printer.get_sides (sides) == "two-sided-long-edge" && sides.size == 3);
    var orientations = new Gee.TreeSet<int> ();
    assert (printer.get_orientations (orientations) == 4);
    var bins = new Gee.TreeSet<string> ();
    assert (printer.get_output_bins (bins) == "face-down");

    taken ();
    /* The default is chosen already; picking another saves it */
    var toggles = all (row ().page, typeof (Gtk.ToggleButton));
    foreach (var widget in toggles.data) {
        var toggle = (Gtk.ToggleButton) widget;
        if (toggle.label == "2") {
            assert (toggle.active);
        } else if (toggle.label == "4") {
            toggle.clicked ();
        }
    }

    var made = taken ();
    assert (made.length == 2);
    assert (made[0] == "PrinterDeleteOptionDefault ('Office', 'number-up')");
    assert (made[1] == "PrinterAddOptionDefault ('Office', 'number-up', ['4'])");
}

void test_settings_are_saved () {
    var printer = row ().printer;
    taken ();
    printer.location = "Room 5";
    assert (printer.location == "Room 5");
    printer.info = "Back Office";
    assert (says (row (), "Back Office"));
    printer.is_shared = true;
    printer.set_as_default ();
    var made = taken ();
    assert (made[0] == "PrinterSetLocation ('Office', 'Room 5')");
    assert (made[1] == "PrinterSetInfo ('Office', 'Back Office')");
    assert (made[2] == "PrinterSetShared ('Office', true)");
    assert (made[3] == "PrinterSetDefault ('Office',)");

    /* The page's switch turns the printer off, and its queue */
    var switches = all (row ().page, typeof (Gtk.Switch));
    Gtk.Switch? status = null;
    foreach (var widget in switches.data) {
        if (widget.get_ancestor (typeof (Gtk.Grid)) == null || widget.get_ancestor (typeof (Gtk.Stack)) == null) {
            status = (Gtk.Switch) widget;
        }
    }

    assert (status != null && status.active);
    status.active = false;
    made = taken ();
    assert (made.length == 2);
    assert (made[0] == "PrinterSetEnabled ('Office', false)");
    assert (made[1].has_prefix ("PrinterSetAcceptJobs ('Office', false"));
}

void test_state_changes () {
    var printer = row ().printer;
    emit ("PrinterStateChanged", printer_event ("Office", "toner-low"));
    assert (printer.state_reasons == "Low on toner");
    assert (says (row (), "Low on toner"));
    emit ("PrinterStateChanged", printer_event ("Office", "offline"));
    assert (printer.is_offline && says (row (), "Offline"));
    emit ("PrinterStateChanged", printer_event ("Office", "something-new"));
    assert (says (row (), "something-new"));
    /* Another printer's news changes nothing here */
    emit ("PrinterStateChanged", printer_event ("Elsewhere", "toner-empty"));
    assert (says (row (), "something-new"));
}

Printers.JobRow job_row (int uid) {
    var rows = all (row ().page, typeof (Printers.JobRow));
    foreach (var widget in rows.data) {
        if (((Printers.JobRow) widget).job.uid == uid) {
            return (Printers.JobRow) widget;
        }
    }

    assert_not_reached ();
}

void test_jobs () {
    var printing = job_row (11);
    var done = job_row (12);
    assert (printing.job.is_ongoing && !done.job.is_ongoing);
    assert (says (printing, "report.pdf") && says (printing, "In Progress"));
    assert (says (done, "Completed"));
    /* Unfinished jobs come first */
    assert (printing.get_index () < done.get_index ());

    taken ();
    var buttons = all (printing, typeof (Gtk.Button));
    foreach (var widget in buttons.data) {
        var button = (Gtk.Button) widget;
        if (button.label == "Pause") {
            button.clicked ();
        }
    }

    assert (taken ()[0] == "JobSetHoldUntil (11, 'indefinite')");

    emit ("JobStateChanged", new Variant ("(sssusbuussu)", "", "", "Office", 3u, "none", true, 11u, 4u, "", "", 0u));
    assert (printing.job.state == CUPS.IPP.JobState.HELD);
    assert (says (printing, "On Hold"));

    printing.job.resume ();
    printing.job.stop ();
    var made = taken ();
    assert (made[0] == "JobSetHoldUntil (11, 'no-hold')");
    assert (made[1] == "JobCancelPurge (11, false)");

    emit ("JobCompleted", new Variant ("(sssusbuussu)", "", "", "Office", 3u, "none", true, 11u, 9u, "", "", 1u));
    assert (!printing.job.is_ongoing && says (printing, "Completed"));
}

void test_device_names () {
    var device = new Printers.TempDevice ();
    assert (device.get_make_from_id () == null);
    device.device_id = "MFG:Acme;junk;MDL:3000 Pro;";
    assert (device.get_make_from_id () == "Acme");
    assert (device.get_model_from_id () == "3000 Pro");
}

/* Last: the printer is gone afterwards */
void test_deleted () {
    emit ("PrinterDeleted", printer_event ("Office", "none"));
    assert (all (page_widget, typeof (Printers.PrinterRow)).length == 0);
    assert (says (page_widget, "No Printers Available"));
}

int main (string[] args) {
    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);

    /* Not GTestDBus: the watcher it forks hangs in Mesa's exit handlers once GTK is up */
    Subprocess bus;
    try {
        var folder = DirUtils.make_tmp ("printers-test-XXXXXX");
        var socket = Path.build_filename (folder, "cups.sock");
        Environment.set_variable ("CUPS_SERVER", socket, true);
        Environment.set_variable ("CUPS_USER", Environment.get_user_name (), true);

        bus = new Subprocess.newv ({ "dbus-daemon", "--session", "--nofork", "--print-address" },
                                   SubprocessFlags.STDOUT_PIPE);
        var address = new DataInputStream (bus.get_stdout_pipe ()).read_line ();
        Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", address, true);
        calls = new GenericArray<string> ();
        server = new DBusConnection.for_address_sync (address,
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        server.add_filter (serve);
        foreach (unowned var name in new string[] { "org.opensuse.CupsPkHelper.Mechanism", "org.cups.cupsd.Notifier" }) {
            server.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                              new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1);
        }

        FakeCups.start (socket);
    } catch (Error e) {
        return 77;
    }

    if (!Gtk.init_check ()) {
        bus.force_exit ();
        return 77;
    }

    var plug = new Printers.Plug ();
    page_widget = plug.get_widget ();
    window = new Gtk.Window () { child = page_widget, default_width = 900, default_height = 700 };
    window.present ();
    settle (500);

    Test.add_func ("/printers/listing", test_listing);
    Test.add_func ("/printers/supplies", test_supplies);
    Test.add_func ("/printers/page-setup", test_page_setup);
    Test.add_func ("/printers/settings", test_settings_are_saved);
    Test.add_func ("/printers/state", test_state_changes);
    Test.add_func ("/printers/jobs", test_jobs);
    Test.add_func ("/printers/device-id", test_device_names);
    Test.add_func ("/printers/deleted", test_deleted);
    var status = Test.run ();
    bus.force_exit ();
    return status;
}
