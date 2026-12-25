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
/* What the next device search and the next change to a printer are answered with */
string devices_error;
bool refuse_changes;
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
        if (message.get_member () == "DevicesGet") {
            reply.set_body (new Variant.tuple ({ new Variant.string (devices_error), devices () }));
        } else if (refuse_changes) {
            reply = new DBusMessage.method_error_literal (message, "org.freedesktop.DBus.Error.AccessDenied",
                                                          "Not authorized to change printers");
        } else {
            reply.set_body (new Variant ("(s)", ""));
        }
    } else if (message.get_interface () == "org.freedesktop.Accounts") {
        /* Granite asks for the person's colour scheme */
        reply.set_body (new Variant ("(o)", "/org/freedesktop/Accounts/User1000"));
    } else if (message.get_interface () == "org.freedesktop.DBus.Properties" && message.get_member () == "Get") {
        reply = new DBusMessage.method_error_literal (message, "org.freedesktop.DBus.Error.UnknownProperty",
                                                      "No such property");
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

/* What cups-pk-helper finds, as "attribute:number" */
Variant devices () {
    var found = new VariantBuilder (new VariantType ("a{ss}"));
    string[,] list = {
        { "network", "Network Queue", "lpd", "", "Unknown" },
        { "direct", "USB Printer", "usb://Acme/3000%20Pro", "MFG:Acme;MDL:3000 Pro;", "Acme 3000 Pro" },
        { "network", "Office/Net #2", "ipp://printer.invalid/ipp", "MFG:Zeta;MDL:One;", "Zeta One" },
        { "serial", "Serial Line", "serial:/dev/ttyS0", "", "" },
        { "direct", "Another USB", "usb://Acme/100", "", "" },
        { "file", "To A File", "file", "", "" }
    };
    for (int i = 0; i < list.length[0]; i++) {
        found.add ("{ss}", "device-class:%d".printf (i), list[i, 0]);
        found.add ("{ss}", "device-info:%d".printf (i), list[i, 1]);
        found.add ("{ss}", "device-uri:%d".printf (i), list[i, 2]);
        found.add ("{ss}", "device-id:%d".printf (i), list[i, 3]);
        found.add ("{ss}", "device-make-and-model:%d".printf (i), list[i, 4]);
        found.add ("{ss}", "device-location:%d".printf (i), "");
    }

    return found.end ();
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
    assert_cmpint ((int) rows.length, CompareOperator.EQ, 1);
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
    assert_true (says (row (), "Office Laser"));
    assert_true (says (row (), "Ready"));
    var printer = row ().printer;
    assert_true (printer.is_default);
    assert_cmpstr (printer.location, CompareOperator.EQ, "Room 4");
    assert_cmpstr (printer.make_and_model, CompareOperator.EQ, "Acme 3000");
    assert_true (printer.is_enabled);
    assert_false (printer.is_offline);
    assert_false (printer.is_shared);
}

void test_supplies () {
    var levels = row ().printer.get_color_levels ();
    assert_cmpint ((int) levels.size, CompareOperator.EQ, 2);
    /* Cyan goes before black, as on the cartridges */
    assert_cmpstr (levels[0].name, CompareOperator.EQ, "Cyan");
    assert_cmpint ((int) levels[0].level, CompareOperator.EQ, 90);
    assert_cmpstr (levels[1].name, CompareOperator.EQ, "Black");
    assert_cmpint ((int) levels[1].level, CompareOperator.EQ, 40);
    assert_cmpint ((int) levels[1].level_max, CompareOperator.EQ, 100);
    assert_cmpint ((int) all (row ().page, typeof (Gtk.LevelBar)).length, CompareOperator.EQ, 2);
}

void test_page_setup () {
    var printer = row ().printer;
    var pages = new Gee.TreeSet<int> ();
    assert_cmpint ((int) printer.get_pages_per_sheet (pages), CompareOperator.EQ, 2);
    assert_cmpint ((int) pages.size, CompareOperator.EQ, 3);
    var sides = new Gee.TreeSet<string> ();
    assert_cmpstr (printer.get_sides (sides), CompareOperator.EQ, "two-sided-long-edge");
    assert_cmpint ((int) sides.size, CompareOperator.EQ, 3);
    var orientations = new Gee.TreeSet<int> ();
    assert_cmpint ((int) printer.get_orientations (orientations), CompareOperator.EQ, 4);
    var bins = new Gee.TreeSet<string> ();
    assert_cmpstr (printer.get_output_bins (bins), CompareOperator.EQ, "face-down");

    taken ();
    /* The default is chosen already; picking another saves it */
    var toggles = all (row ().page, typeof (Gtk.ToggleButton));
    foreach (var widget in toggles.data) {
        var toggle = (Gtk.ToggleButton) widget;
        if (toggle.label == "2") {
            assert_true (toggle.active);
        } else if (toggle.label == "4") {
            toggle.clicked ();
        }
    }

    var made = taken ();
    assert_cmpint ((int) made.length, CompareOperator.EQ, 2);
    assert_cmpstr (made[0], CompareOperator.EQ, "PrinterDeleteOptionDefault ('Office', 'number-up')");
    assert_cmpstr (made[1], CompareOperator.EQ, "PrinterAddOptionDefault ('Office', 'number-up', ['4'])");
}

void test_settings_are_saved () {
    var printer = row ().printer;
    taken ();
    printer.location = "Room 5";
    assert_cmpstr (printer.location, CompareOperator.EQ, "Room 5");
    printer.info = "Back Office";
    assert_true (says (row (), "Back Office"));
    printer.is_shared = true;
    printer.set_as_default ();
    var made = taken ();
    assert_cmpstr (made[0], CompareOperator.EQ, "PrinterSetLocation ('Office', 'Room 5')");
    assert_cmpstr (made[1], CompareOperator.EQ, "PrinterSetInfo ('Office', 'Back Office')");
    assert_cmpstr (made[2], CompareOperator.EQ, "PrinterSetShared ('Office', true)");
    assert_cmpstr (made[3], CompareOperator.EQ, "PrinterSetDefault ('Office',)");

    /* The page's switch turns the printer off, and its queue */
    var switches = all (row ().page, typeof (Gtk.Switch));
    Gtk.Switch? status = null;
    foreach (var widget in switches.data) {
        if (widget.get_ancestor (typeof (Gtk.Grid)) == null || widget.get_ancestor (typeof (Gtk.Stack)) == null) {
            status = (Gtk.Switch) widget;
        }
    }

    assert_nonnull (status);
    assert_true (status.active);
    status.active = false;
    made = taken ();
    assert_cmpint ((int) made.length, CompareOperator.EQ, 2);
    assert_cmpstr (made[0], CompareOperator.EQ, "PrinterSetEnabled ('Office', false)");
    assert_true (made[1].has_prefix ("PrinterSetAcceptJobs ('Office', false"));
}

void test_state_changes () {
    var printer = row ().printer;
    emit ("PrinterStateChanged", printer_event ("Office", "toner-low"));
    assert_cmpstr (printer.state_reasons, CompareOperator.EQ, "Low on toner");
    assert_true (says (row (), "Low on toner"));
    emit ("PrinterStateChanged", printer_event ("Office", "offline"));
    assert_true (printer.is_offline);
    assert_true (says (row (), "Offline"));
    emit ("PrinterStateChanged", printer_event ("Office", "something-new"));
    assert_true (says (row (), "something-new"));
    /* Another printer's news changes nothing here */
    emit ("PrinterStateChanged", printer_event ("Elsewhere", "toner-empty"));
    assert_true (says (row (), "something-new"));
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
    assert_true (printing.job.is_ongoing);
    assert_false (done.job.is_ongoing);
    assert_true (says (printing, "report.pdf"));
    assert_true (says (printing, "In Progress"));
    assert_true (says (done, "Completed"));
    /* Unfinished jobs come first */
    assert_cmpint (printing.get_index (), CompareOperator.LT, done.get_index ());

    taken ();
    var buttons = all (printing, typeof (Gtk.Button));
    foreach (var widget in buttons.data) {
        var button = (Gtk.Button) widget;
        if (button.label == "Pause") {
            button.clicked ();
        }
    }

    assert_cmpstr (taken ()[0], CompareOperator.EQ, "JobSetHoldUntil (11, 'indefinite')");

    emit ("JobStateChanged", new Variant ("(sssusbuussu)", "", "", "Office", 3u, "none", true, 11u, 4u, "", "", 0u));
    assert_cmpint (printing.job.state, CompareOperator.EQ, CUPS.IPP.JobState.HELD);
    assert_true (says (printing, "On Hold"));

    printing.job.resume ();
    printing.job.stop ();
    var made = taken ();
    assert_cmpstr (made[0], CompareOperator.EQ, "JobSetHoldUntil (11, 'no-hold')");
    assert_cmpstr (made[1], CompareOperator.EQ, "JobCancelPurge (11, false)");

    emit ("JobCompleted", new Variant ("(sssusbuussu)", "", "", "Office", 3u, "none", true, 11u, 9u, "", "", 1u));
    assert_false (printing.job.is_ongoing);
    assert_true (says (printing, "Completed"));
}

void test_device_names () {
    var device = new Printers.TempDevice ();
    assert_null (device.get_make_from_id ());
    device.device_id = "MFG:Acme;junk;MDL:3000 Pro;";
    assert_cmpstr (device.get_make_from_id (), CompareOperator.EQ, "Acme");
    assert_cmpstr (device.get_model_from_id (), CompareOperator.EQ, "3000 Pro");
}

void spin_until (owned SourceFunc done) {
    var deadline = get_monotonic_time () + 20 * TimeSpan.SECOND;
    while (!done ()) {
        assert_cmpint ((int) ((deadline - get_monotonic_time ()) / 1000), CompareOperator.GT, 0);
        MainContext.default ().iteration (false);
        Thread.usleep (1000);
    }
}

Gtk.Button button (Gtk.Widget root, string label) {
    var found = all (root, typeof (Gtk.Button));
    foreach (unowned var widget in found.data) {
        if (((Gtk.Button) widget).label == label) {
            return (Gtk.Button) widget;
        }
    }

    assert_not_reached ();
}

Printers.AddDialog add_dialog () {
    var dialog = new Printers.AddDialog ();
    dialog.present ();
    return dialog;
}

Gtk.ListBox device_list (Printers.AddDialog dialog) {
    return (Gtk.ListBox) all (dialog, typeof (Gtk.ListBox))[0];
}

/* The listed printers, in the order shown */
string listed (Gtk.ListBox list) {
    string[] names = {};
    for (int i = 0; list.get_row_at_index (i) != null; i++) {
        names += ((Printers.AddDialog.TempDeviceRow) list.get_row_at_index (i)).temp_device.device_info;
    }

    return string.joinv (",", names);
}

void choose_device (Printers.AddDialog dialog, string name) {
    var list = device_list (dialog);
    spin_until (() => list.get_row_at_index (5) != null);
    for (int i = 0; list.get_row_at_index (i) != null; i++) {
        var row = (Printers.AddDialog.TempDeviceRow) list.get_row_at_index (i);
        if (row.temp_device.device_info == name) {
            list.select_row (row);
        }
    }

    button (dialog, "Next").clicked ();
}

/* The page shown after Next: its navigation view keeps the first page too */
Gtk.Widget setup_page (Printers.AddDialog dialog) {
    var views = all (dialog, typeof (Adw.NavigationView));
    return ((Adw.NavigationView) views[0]).visible_page;
}

Gtk.ListBox driver_list (Printers.AddDialog dialog) {
    var found = all (setup_page (dialog), typeof (Gtk.ListBox));
    return (Gtk.ListBox) found[0];
}

string drivers (Printers.AddDialog dialog) {
    string[] names = {};
    var list = driver_list (dialog);
    for (int i = 0; list.get_row_at_index (i) != null; i++) {
        names += ((Printers.AddDialog.DriverRow) list.get_row_at_index (i)).driver.ppd_name;
    }

    return string.joinv (",", names);
}

void test_devices_found () {
    var dialog = add_dialog ();
    var list = device_list (dialog);
    spin_until (() => list.get_row_at_index (5) != null);
    /* Local printers first, then reachable network ones, then the rest by name */
    assert_cmpstr (listed (list), CompareOperator.EQ,
                   "Another USB,USB Printer,Office/Net #2,Network Queue,Serial Line,To A File");
    assert_true (says (list, "Local Printers"));
    assert_true (says (list, "Available Network Printers"));
    assert_true (says (list, "Network Printers"));
    assert_true (says (list, "Serial"));
    assert_true (says (list, "file"));
    assert_false (button (dialog, "Next").sensitive);
    list.select_row (list.get_row_at_index (0));
    assert_true (button (dialog, "Next").sensitive);

    /* Looking again lists them again, once each */
    taken ();
    button (dialog, "Refresh").clicked ();
    spin_until (() => list.get_row_at_index (5) != null && button (dialog, "Refresh").sensitive);
    assert_null (list.get_row_at_index (6));
    button (dialog, "Cancel").clicked ();
    assert_false (dialog.visible);
}

void test_search_fails () {
    devices_error = "The print server is not answering";
    var dialog = add_dialog ();
    spin_until (() => says (dialog, "Impossible to list all available printers"));
    assert_true (says (dialog, "The print server is not answering"));
    button (setup_page (dialog), "Cancel").clicked ();
    assert_false (dialog.visible);
}

void test_add_printer () {
    var dialog = add_dialog ();
    choose_device (dialog, "USB Printer");
    spin_until (() => drivers (dialog) == "acme-3000.ppd,acme-100.ppd");
    var page = setup_page (dialog);
    /* The maker the printer names is chosen, and its model offered as the description */
    var entries = all (page, typeof (Granite.ValidatedEntry));
    assert_cmpint ((int) entries.length, CompareOperator.EQ, 1);
    var description = (Granite.ValidatedEntry) entries[0];
    assert_cmpstr (description.text, CompareOperator.EQ, "3000 Pro");

    var add = button (page, "Add Printer");
    var list = driver_list (dialog);
    spin_until (() => list.get_selected_row () != null || list.get_row_at_index (1) != null);
    list.select_row (list.get_row_at_index (1));
    assert_true (add.sensitive);
    description.text = "";
    assert_false (add.sensitive);
    description.text = "Front Desk";

    /* Another maker lists its own drivers, the last one the server sent among them */
    var makes = (Gtk.TreeView) all (page, typeof (Gtk.TreeView))[0];
    makes.get_selection ().select_path (new Gtk.TreePath.from_indices (1));
    spin_until (() => drivers (dialog) == "zeta.ppd");
    assert_false (add.sensitive);
    driver_list (dialog).select_row (driver_list (dialog).get_row_at_index (0));

    taken ();
    add.clicked ();
    var made = taken ();
    assert_cmpint (made.length, CompareOperator.EQ, 3);
    assert_cmpstr (made[0], CompareOperator.EQ,
                   "PrinterAdd ('USB_Printer', 'usb://Acme/3000%20Pro', 'zeta.ppd', 'Front Desk', '')");
    assert_cmpstr (made[1], CompareOperator.EQ, "PrinterSetEnabled ('USB_Printer', true)");
    assert_true (made[2].has_prefix ("PrinterSetAcceptJobs ('USB_Printer', true"));
    assert_false (dialog.visible);
}

void test_add_by_address () {
    var dialog = add_dialog ();
    choose_device (dialog, "Network Queue");
    spin_until (() => drivers (dialog) != "");
    var page = setup_page (dialog);
    var entries = all (page, typeof (Granite.ValidatedEntry));
    assert_cmpint ((int) entries.length, CompareOperator.EQ, 2);
    var description = (Granite.ValidatedEntry) entries[0];
    var address = (Granite.ValidatedEntry) entries[1];
    var add = button (page, "Add Printer");
    description.text = "Lab";
    driver_list (dialog).select_row (driver_list (dialog).get_row_at_index (0));
    /* "lpd" is only the protocol: an address is still needed */
    assert_false (add.sensitive);
    assert_false (address.is_valid);
    address.text = "lpd://host.invalid/queue";
    assert_true (add.sensitive);

    /* Back returns to the list without adding anything */
    taken ();
    button (page, "Back").clicked ();
    assert_cmpint (taken ().length, CompareOperator.EQ, 0);
    spin_until (() => ((Adw.NavigationView) all (dialog, typeof (Adw.NavigationView))[0]).visible_page.title
                      == "Select Printer");
    dialog.destroy ();
}

/* A refused addition is reported as critical, which ends a test program */
void test_add_refused () {
    if (Test.subprocess ()) {
        refuse_changes = true;
        var dialog = add_dialog ();
        choose_device (dialog, "USB Printer");
        spin_until (() => drivers (dialog) != "");
        var list = driver_list (dialog);
        list.select_row (list.get_row_at_index (0));
        button (setup_page (dialog), "Add Printer").clicked ();
        return;
    }

    Test.trap_subprocess (null, 0, 0);
    Test.trap_assert_failed ();
    Test.trap_assert_stderr ("*Not authorized to change printers*");
}

void test_remove_printer () {
    var printer = row ().printer;
    taken ();
    var dialog = new Printers.RemoveDialog (printer);
    assert_cmpstr (dialog.primary_text, CompareOperator.EQ,
                   "Are You Sure You Want To Remove '%s'?".printf (printer.info));
    dialog.present ();
    dialog.response (Gtk.ResponseType.CANCEL);
    assert_cmpint (taken ().length, CompareOperator.EQ, 0);

    dialog = new Printers.RemoveDialog (printer);
    dialog.present ();
    dialog.response (0);
    assert_cmpstr (taken ()[0], CompareOperator.EQ, "PrinterDelete ('Office',)");
}

void set_up (void* fixture) {
    devices_error = "";
    refuse_changes = false;
    var plug = new Printers.Plug ();
    page_widget = plug.get_widget ();
    window = new Gtk.Window () { child = page_widget, default_width = 900, default_height = 700 };
    window.present ();
    settle (500);
    taken ();
}

void tear_down (void* fixture) {
    var toplevels = Gtk.Window.get_toplevels ();
    Gtk.Window[] open = {};
    for (uint i = 0; i < toplevels.get_n_items (); i++) {
        open += (Gtk.Window) toplevels.get_item (i);
    }

    foreach (unowned var toplevel in open) {
        toplevel.destroy ();
    }

    page_widget = null;
    window = null;
    settle (100);
}

void test_deleted () {
    emit ("PrinterDeleted", printer_event ("Office", "none"));
    assert_cmpint ((int) all (page_widget, typeof (Printers.PrinterRow)).length, CompareOperator.EQ, 0);
    assert_true (says (page_widget, "No Printers Available"));
}

/* Kept to the end: letting go of it waits for connections the libraries never drop */
TestDBus bus;

int main (string[] args) {
    Test.init (ref args);
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);

    try {
        var folder = DirUtils.make_tmp ("printers-test-XXXXXX");
        var socket = Path.build_filename (folder, "cups.sock");
        Environment.set_variable ("CUPS_SERVER", socket, true);
        Environment.set_variable ("CUPS_USER", Environment.get_user_name (), true);

        /* Before GTK: starting the bus forks, and a fork with graphics drivers loaded can hang as it exits.
         * It hides the display, so that is put back */
        var display = Environment.get_variable ("DISPLAY");
        bus = new TestDBus (TestDBusFlags.NONE);
        bus.up ();
        Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", bus.get_bus_address (), true);
        if (display != null) {
            Environment.set_variable ("DISPLAY", display, true);
        }

        calls = new GenericArray<string> ();
        server = new DBusConnection.for_address_sync (bus.get_bus_address (),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        server.exit_on_close = false;
        server.add_filter (serve);
        foreach (unowned var name in new string[] {
                "org.opensuse.CupsPkHelper.Mechanism", "org.cups.cupsd.Notifier", "org.freedesktop.Accounts"
            }) {
            server.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                              new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1);
        }

        FakeCups.start (socket);
    } catch (Error e) {
        return 77;
    }

    if (!Gtk.init_check ()) {
        bus.stop ();
        return 77;
    }

    var suite = new TestSuite ("printers");
    suite.add (new TestCase ("listing", set_up, (fixture) => test_listing (), tear_down));
    suite.add (new TestCase ("supplies", set_up, (fixture) => test_supplies (), tear_down));
    suite.add (new TestCase ("page-setup", set_up, (fixture) => test_page_setup (), tear_down));
    suite.add (new TestCase ("settings", set_up, (fixture) => test_settings_are_saved (), tear_down));
    suite.add (new TestCase ("state", set_up, (fixture) => test_state_changes (), tear_down));
    suite.add (new TestCase ("jobs", set_up, (fixture) => test_jobs (), tear_down));
    suite.add (new TestCase ("device-id", set_up, (fixture) => test_device_names (), tear_down));
    suite.add (new TestCase ("devices", set_up, (fixture) => test_devices_found (), tear_down));
    suite.add (new TestCase ("search-fails", set_up, (fixture) => test_search_fails (), tear_down));
    suite.add (new TestCase ("add", set_up, (fixture) => test_add_printer (), tear_down));
    suite.add (new TestCase ("add-by-address", set_up, (fixture) => test_add_by_address (), tear_down));
    suite.add (new TestCase ("add-refused", set_up, (fixture) => test_add_refused (), tear_down));
    suite.add (new TestCase ("remove", set_up, (fixture) => test_remove_printer (), tear_down));
    suite.add (new TestCase ("deleted", set_up, (fixture) => test_deleted (), tear_down));
    TestSuite.get_root ().add_suite ((owned) suite);
    var status = Test.run ();
    bus.stop ();
    return status;
}
