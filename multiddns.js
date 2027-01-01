/*
 * Multi DDNS Manager (ArchismanCoder) for Asuswrt-Merlin
 * https://github.com/ArchismanKarmakar/multi-ddns-mgr-asus-merlin-fw
 *
 * Adds an entry to the server list of the router's DDNS page. While it is
 * selected, the page shows this manager instead of the firmware's fields. The
 * firmware's own settings are never sent from here.
 *
 * The router's web server runs its template tags in scripts too, so none of
 * them may appear in this file.
 */
(function() {
"use strict";
var TITLE = "Multi DDNS Manager (ArchismanCoder)";
var MAX = 8;

// name, user name (0 no, 1 needed, 2 optional), what the secret is called, hint
var PROVIDERS = {
	desec:["deSEC (dedyn.io)", 0, "Token", "Host name such as name.dedyn.io, or your own domain at deSEC"],
	cloudflare:["Cloudflare", 0, "API token", "Token permissions: Zone - Zone - Read and Zone - DNS - Edit, for this zone only"],
	duckdns:["DuckDNS", 0, "Token", "Host name such as name.duckdns.org"],
	dynv6:["dynv6", 0, "Token", "Host name such as name.dynv6.net"],
	dynu:["Dynu", 2, "Password", "User name is optional with an IP update password"],
	noip:["No-IP", 1, "Password", "User name and password, or a DDNS key"],
	he:["Hurricane Electric (dns.he.net)", 0, "DDNS key", "Create the A and AAAA records there first, as dynamic records"],
	ipv64:["IPv64.net", 0, "Update token", "Host name such as name.ipv64.net"],
	ydns:["YDNS", 1, "API password", "The user name and password from the API section of your account"],
	freemyip:["freemyip.com", 0, "Token", "Host name such as name.freemyip.com"],
	freedns:["FreeDNS (afraid.org)", 0, "Update token", "Every record has a token of its own there: add IPv4 and IPv6 as two services"],
	dyn:["Dyn", 1, "Updater client key", "Your Dyn user name and its updater client key"],
	custom:["Other (update URL)", 2, "Token or password", "Any provider that is updated by opening a URL"]
};
var FIELDS = ["PROVIDER", "HOST4", "HOST6", "USERNAME", "URL", "MATCH"];
var GLOBALS = ["IP4_SOURCE", "IP6_SOURCE", "WATCH_ASUS", "FORCE_DAYS"];

var sel, opt;		// the firmware's server list and our entry in it
var st = null;		// last status from the router
var shown = false;	// our part of the page is on
var editing = null;	// null, "new", or the number of a service
var waiting = null, waited = 0, action = "";	// the request that is being worked on
var filled = false;	// the general settings are in the form

function $id(id) { return $("#mdm_" + id); }
function esc(s) { return $("<div>").text(s === null || s === undefined ? "" : String(s)).html().replace(/"/g, "&quot;"); }
function message(text, bad) {
	$id("msg").attr("class", bad ? "mdm-err" : "mdm-ok").text(text);
	if (text) $id("msg")[0].scrollIntoView({ block:"nearest" });
}

/* ---- the page ---- */
var CSS = ".mdm-off { display:none !important; }" +
	"tr.mdm-on { display:table-row !important; }" +
	"#mdm table { margin-top:12px; }" +
	"#mdm .mdm-note { color:var(--wrt-badge-warning-color,#FFCC00); }" +
	"#mdm .mdm-dim, #mdm .mdm-dim td { color:var(--wrt-text-secondary,#B5C0C4); }" +
	"#mdm td .mdm-dim, #mdm td .mdm-note { margin-left:0; }" +
	"#mdm .mdm-good { color:#7BD88F; }" +
	"#mdm .mdm-err, #mdm .mdm-bad { color:#FF9A9A; }" +
	"#mdm .mdm-err { font-weight:bold; margin:10px 5px; } #mdm .mdm-ok { color:#7BD88F; margin:10px 5px; }" +
	"#mdm .mdm-ip { font-family:Consolas,'Lucida Console',monospace; font-size:12px; word-break:break-all; color:var(--wrt-text-color,#FFFFFF); }" +
	"#mdm_list { table-layout:fixed; } #mdm_list th, #mdm_list td { text-align:left; padding:6px 8px; overflow-wrap:break-word; vertical-align:top; }" +
	"#mdm a, #mdm_note a { text-decoration:underline; cursor:pointer; color:var(--wrt-badge-warning-color,#FFCC00); }" +
	"#mdm_list a { display:inline-block; margin-right:10px; }" +
	"#mdm_history { background-color:var(--surface-panel,#2B373B); color:var(--wrt-text-color,#FFFFFF); padding:8px; margin:0; white-space:pre-wrap; max-height:220px; overflow:auto; font-family:Consolas,'Lucida Console',monospace; font-size:12px; }" +
	"#mdm_note { margin-top:5px; color:var(--wrt-badge-warning-color,#FFCC00); }";

function table(title, body, id) {
	return '<table width="100%" border="1" align="center" cellpadding="4" cellspacing="0" bordercolor="#6b8fa3" class="FormTable"' + (id ? ' id="mdm_' + id + '"' : "") + ">" +
		'<thead><tr><td colspan="2">' + title + "</td></tr></thead>" + body + "</table>";
}
function row(id, label, content) { return '<tr id="mdm_r_' + id + '"><th id="mdm_l_' + id + '">' + label + "</th><td>" + content + "</td></tr>"; }
function text(id, cls, max, type) {
	return '<input type="' + (type || "text") + '" id="mdm_' + id + '" class="' + cls + '" maxlength="' + max + '" autocomplete="' + (type ? "new-password" : "off") + '" autocorrect="off" autocapitalize="off" spellcheck="false">';
}
function list(id, options) {
	return '<select id="mdm_' + id + '" class="input_option">' + $.map(options, function(o) { return '<option value="' + o[0] + '">' + o[1] + "</option>"; }).join("") + "</select>";
}
function button(what, label) { return '<input type="button" class="button_gen mdm-act" data-do="' + what + '" value="' + label + '"> '; }

function build() {
	var providers = [["", "Select"]];
	$.each(PROVIDERS, function(k, p) { providers.push([k, p[0]]); });
	return '<div id="mdm" class="mdm-off">' +
	table("Multi DDNS Manager",
		row("on", "Enable Multi DDNS Manager", '<input type="radio" name="" id="mdm_on1" class="input" value="1"><label for="mdm_on1">Yes</label> <input type="radio" name="" id="mdm_on0" class="input" value="0"><label for="mdm_on0">No</label>' +
			'<div class="mdm-dim" style="margin-top:4px;">Keeps all services below up to date at the same time. They do not depend on each other: if one fails, the others go on.</div>') +
		row("ip", "This router", '<span id="mdm_ips" class="mdm-ip">Loading...</span>')) +
	'<table width="100%" border="1" align="center" cellpadding="4" cellspacing="0" bordercolor="#6b8fa3" class="FormTable_table" id="mdm_list">' +
		'<colgroup><col style="width:28%;"><col style="width:20%;"><col style="width:33%;"><col style="width:19%;"></colgroup><thead><tr><td colspan="4">Services</td></tr></thead>' +
		'<tbody><tr><th>Service</th><th>IPv4 in the DNS</th><th>IPv6 in the DNS</th><th></th></tr></tbody>' +
		'<tbody id="mdm_rows"></tbody></table>' +
	'<div id="mdm_add" style="margin:10px 0 0 5px;">' + button("add", "Add service") + "</div>" +
	table('<div id="mdm_formTitle"></div>',
		row("PROVIDER", "Provider", list("PROVIDER", providers) + '<div id="mdm_hint" class="mdm-note" style="margin-top:4px;"></div>') +
		row("mode", "Use it for", list("mode", [["both", "IPv4 and IPv6, one name"], ["split", "IPv4 and IPv6, a name each"], ["4", "IPv4 only"], ["6", "IPv6 only"]])) +
		row("HOST4", "Host name", text("HOST4", "input_32_table", 253)) +
		row("HOST6", "Host name for IPv6", text("HOST6", "input_32_table", 253)) +
		row("USERNAME", "User name", text("USERNAME", "input_32_table", 200)) +
		row("TOKEN", "Token", text("TOKEN", "input_32_table", 400, "password")) +
		row("URL", "Update URL", '<input type="text" id="mdm_URL" class="input_32_table" style="width:95%;" maxlength="900" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false"><div class="mdm-dim">Use {host}, {ip4}, {ip6}, {user} and {token}. Example: https://example.com/update?host={host}&amp;ip={ip4}&amp;key={token}</div>') +
		row("MATCH", "Answer if it worked", text("MATCH", "input_32_table", 200) + '<div class="mdm-dim">Such as good|nochg. Empty: any success</div>') +
		'<tr><th></th><td>' + button("save", "Save service") + button("cancel", "Cancel") + "</td></tr>", "form") +
	table("Advanced",
		row("IP4_SOURCE", "IPv4 address from", list("IP4_SOURCE", [["auto", "Automatic"], ["wan", "WAN connection"], ["web", "Ask a web service"]]) + ' <span class="mdm-dim">Automatic asks only behind another router</span>') +
		row("IP6_SOURCE", "IPv6 address from", list("IP6_SOURCE", [["auto", "Automatic"], ["lan", "LAN side of the router"], ["wan", "WAN connection"]])) +
		row("WATCH_ASUS", "Repair the router's own DDNS", list("WATCH_ASUS", [["1", "Yes"], ["0", "No"]]) + ' <span class="mdm-dim">Tells the firmware to update it if the DNS has an old address</span>') +
		row("FORCE_DAYS", "Send again every", text("FORCE_DAYS", "input_6_table", 2) + ' <span class="mdm-dim">days without a change. 0: never</span>')) +
	table("Tools", "<tr><th>Actions</th><td>" + button("refresh", "Refresh") + button("update", "Update all now") + button("uninstall", "Uninstall") + "</td></tr>") +
	table("Log", '<tr><td colspan="2" style="padding:0;"><pre id="mdm_history">Nothing yet</pre></td></tr>', "log") +
	'<div id="mdm_msg"></div></div>';
}

/* ---- in and out of the firmware's page ---- */
// Everything of the firmware's that has to go while we are shown. It is done with
// a class, so that the firmware's own scripts can go on showing and hiding things.
function firmwareParts() {
	var line = $(sel).closest("tr"), table = line.closest("table");
	return table.find("tr").not(line).add(table.siblings("table")).add($(sel).siblings().not("#mdm_note")).add("#wan_ip_hide2, #lb_note");
}

function enter() {
	shown = true;
	try { sessionStorage.removeItem("multiddns_view"); } catch (e) {}
	sel.disabled = false;
	sel.selectedIndex = opt.index;
	firmwareParts().addClass("mdm-off");
	$(sel).closest("tr").addClass("mdm-on");
	$("#mdm_note").hide();
	$("#mdm").removeClass("mdm-off");
	if (st && !filled) fillForm();
	// Choosing it means using it. Nothing happens before Apply.
	if (st && st.settings.ENABLED !== "1") setOn(true);
}

function leave() {
	shown = false;
	try { sessionStorage.setItem("multiddns_view", "router"); } catch (e) {}
	$(".mdm-off").not("#mdm").removeClass("mdm-off");
	$(sel).closest("tr").removeClass("mdm-on");
	$("#mdm").addClass("mdm-off");
	note();
	// Choosing one of the firmware's servers needs its DDNS client switched on.
	// Only on the page: it is up to the firmware's Apply, as always.
	if (document.form.ddns_enable_x.value !== "1") {
		if ($("#radio_ddns_enable").length) $("#radio_ddns_enable").trigger("click");
		else $('input[name="ddns_enable_x"][value="1"]').trigger("click");
	}
}

// To the settings of the router's own DDNS
function openRouter() {
	var i, want = (st && st.asus.server) || "WWW.ASUS.COM", event;
	for (i = 0; i < sel.options.length; i++) if (sel.options[i] !== opt && sel.options[i].value === want) break;
	sel.selectedIndex = i < sel.options.length ? i : 0;
	event = document.createEvent("HTMLEvents"); event.initEvent("change", true, false);
	sel.dispatchEvent(event);
}

function note() { $("#mdm_note").toggle(!shown && !!st && st.settings.ENABLED === "1"); }

function start() {
	sel = document.getElementById("ddns_server_x");
	if (!sel || !document.form || !document.form.ddns_enable_x) return;
	$("head").append("<style>" + CSS + "</style>");
	opt = new Option(TITLE, sel.value);
	sel.add(opt);
	// Should the firmware's form ever be sent while this entry is selected, it
	// sends the server that is stored now: ASUS DDNS stays as it is.
	$.each(sel.options, function(i, o) { if (o !== opt && o.defaultSelected) opt.value = o.value; });
	$(sel).parent().append('<div id="mdm_note" style="display:none;">Multi DDNS Manager is on and goes on updating its services next to this. <a>Open it</a></div>');
	$("#mdm_note a").on("click", enter);
	$(".apply_gen").first().before(build());
	$id("mode, #mdm_PROVIDER").on("change", drawForm);
	$("#mdm_on1, #mdm_on0").on("click", function() { setOn(this.value === "1"); });
	$("#mdm").on("click", "[data-do]", function() { if (waiting === null) run($(this).data("do"), $(this).data("id")); });
	// The Enter key would send the firmware's form
	$("#mdm").on("keydown", "input", function(e) { if (e.which === 13 && this.type !== "button") { e.preventDefault(); apply(); } });
	$id("form").hide();

	// Before the firmware's own handler on the list
	sel.parentNode.addEventListener("change", function(e) {
		if (e.target !== sel) return;
		if (sel.selectedIndex === opt.index) { e.stopPropagation(); enter(); }
		else if (shown) leave();
	}, true);
	// The firmware's Apply button, and everything else that would send its form
	$.each(["apply_eula_check", "applyRule", "submitForm"], function(i, name) {
		var firmware = window[name];
		if (typeof firmware === "function") window[name] = function() { return shown ? apply() : firmware.apply(this, arguments); };
	});
	load();
	setInterval(function() { if (shown && waiting === null && !document.hidden) load(); }, 30000);
}

/* ---- status ---- */
function load() {
	$.ajax({ url:"/user/multiddns/status.json", dataType:"json", cache:false, timeout:8000,
		success: function(d) {
			var first = st === null, router = false;
			st = d;
			if (waiting !== null) {
				if (!d.result || d.result.req !== waiting) return again();
				answered(d.result);
			}
			if (first) {
				try { router = sessionStorage.getItem("multiddns_view") === "router"; } catch (e) {}
				if (!shown && d.settings.ENABLED === "1" && !router) enter();
				else if (shown) enter();
			}
			draw();
		},
		error: function() {
			if (waiting !== null) return again();
			if (st === null) send("ACTION=refresh", "refresh", "");	// nothing there yet: ask for it
		}
	});
}

function again() {
	if (++waited > 75) {
		done();
		return message("No answer from the router yet. Check the system log, then reload this page.", true);
	}
	setTimeout(load, 2000);
}
function done() { waiting = null; busy(false); }
function busy(on) { $("#mdm .mdm-act, .apply_gen .button_gen").prop("disabled", on); }

function answered(r) {
	var what = action;
	done();
	if (r.error) return message((what === "save" ? "Not saved: " : "") + r.error, true);
	if (what === "save") {
		filled = false; fillForm(); edit(null);
		if (r.provider) message("Saved, but the provider was not updated: " + r.provider, true);
		else message(st.settings.ENABLED === "1" ? "Saved and applied." : "Saved. Multi DDNS Manager is off.", false);
	}
	else if (what === "update") {
		var bad = $.grep(st.services, function(s) { return s.error; }).length;
		message(bad ? bad + " of " + st.services.length + " services could not be updated, see the list." : "Everything was sent again.", !!bad);
	}
	else message(what === "remove" ? "Service removed." : "", false);
}

function setOn(on) { $("#mdm_on1").prop("checked", on); $("#mdm_on0").prop("checked", !on); }
function fillForm() {
	filled = true;
	setOn(st.settings.ENABLED === "1");
	$.each(GLOBALS, function(i, k) { $id(k).val(st.settings[k]); });
}

function when(t) {
	var m = Math.round((st.time - t) / 60);
	return !t ? "" : m < 2 ? "just now" : m < 120 ? m + " min ago" : m < 2880 ? Math.round(m / 60) + " hours ago" : Math.round(m / 1440) + " days ago";
}
function full(ip) {	// to compare two spellings of an IPv6 address
	if (ip.indexOf(":") < 0) return ip;
	var h = ip.toLowerCase().split("::"), a = h[0] ? h[0].split(":") : [], b = h.length > 1 && h[1] ? h[1].split(":") : [];
	while (h.length > 1 && a.length + b.length < 8) a.push("0");
	return $.map(a.concat(b), function(x) { return ("000" + x).slice(-4); }).join(":");
}
function verdict(dns, ip, sent, proxied) {
	var v;
	if (!dns) v = '<span class="mdm-dim">Not checked yet</span>';
	else if (dns === "none") v = '<span class="mdm-note">No record</span>';
	else {
		v = '<span class="mdm-ip">' + esc(dns) + "</span>";
		if (proxied) v += '<br><span class="mdm-dim">Cloudflare proxy</span>';
		else if (ip) v += full(dns) === full(ip) ? '<br><span class="mdm-good">Correct</span>' : '<br><span class="mdm-note">Not this router</span>';
	}
	return sent === undefined ? v : v + '<br><span class="mdm-dim">' + (sent ? "Sent " + when(sent) : "Not sent yet") + "</span>";
}
function val(s, k) { return decodeURIComponent(s[k] || ""); }
function names(s) { var a = val(s, "HOST4"), b = val(s, "HOST6"); return a && b && a !== b ? [a, b] : [a || b]; }

function draw() {
	var on = st.settings.ENABLED === "1", a = st.asus, out, off = '<span class="mdm-dim">Not used</span>', asus = (a.server || "").indexOf("WWW.ASUS.COM") === 0;
	$id("ips").text(on ? [st.ip4, st.ip6].join("  ").replace(/^\s+|\s+$/g, "") || "No public address at the moment" : "Shown when it is enabled");
	out = "<tr><td>" + (a.host ? "<b>" + (asus ? "ASUS DDNS" : esc(a.server)) + "</b><br>" + esc(a.host) : "<b>ASUS DDNS</b>") + '<br><span class="mdm-dim">By the router itself</span></td>';
	if (a.host) out += "<td>" + verdict(a.dns4, on && st.ip4) + "</td><td>" + (a.ipv6 === "1" || (a.dns6 && a.dns6 !== "none") ? verdict(a.dns6, "") : '<span class="mdm-dim">IPv6 update is off in its settings</span>') + "</td>";
	else out += '<td colspan="2"><span class="mdm-note">Off. Set it up with the firmware as usual to include it.</span></td>';
	out += '<td><a data-do="router">Settings</a></td></tr>';
	$.each(st.services, function(i, s) {
		var h = names(s), p = PROVIDERS[s.PROVIDER] || [s.PROVIDER];
		out += "<tr><td><b>" + esc(p[0]) + "</b><br>" + $.map(h, esc).join("<br>") + "</td>" +
			"<td>" + (s.HOST4 ? verdict(s.dns4, on && st.ip4, s.time4, s.proxied) : off) + "</td>" +
			"<td>" + (s.HOST6 ? verdict(s.dns6, on && st.ip6, s.time6, s.proxied) : off) + "</td>" +
			'<td><a data-do="edit" data-id="' + s.id + '">Edit</a><a data-do="remove" data-id="' + s.id + '">Remove</a></td></tr>';
		if (s.error) out += '<tr><td colspan="4" class="mdm-bad">Last attempt failed: ' + esc(s.error) + ". It is tried again automatically.</td></tr>";
	});
	if (!st.services.length) out += '<tr><td colspan="4"><span class="mdm-note">No other service yet. Add one, better two, so that there is a name that works when ASUS DDNS does not.</span></td></tr>';
	$id("rows").html(out);
	$id("history").text(st.history.slice().reverse().join("\n") || "Nothing yet");
	$id("add").toggle(editing === null && st.services.length < MAX);
	note();
}

/* ---- a service ---- */
function service(id) { return $.grep(st.services, function(s) { return s.id === id; })[0]; }

function edit(id) {
	var s = id === null || id === "new" ? null : service(id), a, b;
	editing = id;
	$id("form").toggle(id !== null);
	$id("add").toggle(id === null && st.services.length < MAX);
	if (id === null) return;
	$id("formTitle").text(s ? "Edit service" : "New service");
	$.each(FIELDS, function(i, k) { $id(k).val(s ? val(s, k) : ""); });
	$id("TOKEN").val("");
	a = $id("HOST4").val(); b = $id("HOST6").val();
	$id("mode").val(!s || a === b ? "both" : !b ? "4" : !a ? "6" : "split");
	if (s && !a) $id("HOST4").val(b);
	message("", false);
	drawForm();
	$id("form")[0].scrollIntoView({ block:"nearest" });
}

// The first field is the name, except with a name each
function drawForm() {
	var p = $id("PROVIDER").val(), d = PROVIDERS[p], s = editing === "new" ? null : service(editing), mode = $id("mode");
	mode.find("option").slice(0, 2).prop("disabled", p === "freedns");
	if (p === "freedns" && !/^[46]$/.test(mode.val())) mode.val("4");
	$id("hint").text(d ? d[3] : "");
	$id("r_mode, #mdm_r_HOST4, #mdm_r_TOKEN").toggle(!!d);
	$id("r_HOST6").toggle(!!d && mode.val() === "split");
	$id("r_USERNAME").toggle(!!d && !!d[1]);
	$id("l_USERNAME").text(d && d[1] === 2 ? "User name (optional)" : "User name");
	$id("r_URL, #mdm_r_MATCH").toggle(p === "custom");
	$id("l_TOKEN").text(d ? d[2] : "Token");
	$id("TOKEN").attr("placeholder", s && s.token && s.PROVIDER === p ? "Stored. Leave empty to keep it" : "");
	$id("l_HOST4").text(mode.val() === "split" ? "Host name for IPv4" : "Host name");
}

/* ---- requests ---- */
// Hands a request to the router, the way add-ons do it. Made by hand: the page's
// own form has the firmware's DDNS settings in it, and those are not ours.
function send(body, what, info) {
	var all = $.extend({}, window.multiddns_settings || {});
	action = what;
	waiting = String(new Date().getTime());
	waited = 0;
	all.multiddns_cfg = waiting + ";" + body;
	busy(true);
	message(info, false);
	$.ajax({ url:"/start_apply.htm", type:"POST", dataType:"text",
		data:{ current_page:"Advanced_ASUSDDNS_Content.asp", next_page:"Advanced_ASUSDDNS_Content.asp", modified:"0", action_mode:"apply",
			action_wait:"0", action_script:"start_multiddns", amng_custom:JSON.stringify(all) },
		complete: function() { setTimeout(load, 1500); } });
}

function run(what, id) {
	switch (what) {
		case "router": return openRouter();
		case "add": return edit("new");
		case "edit": return edit(id);
		case "cancel": message("", false); return edit(null);
		case "save": return apply();
		case "refresh": return send("ACTION=refresh", what, "Reading the status...");
		case "update": return send("ACTION=update", what, "Sending everything again, this takes a few seconds...");
		case "remove":
			if (!confirm("Remove " + names(service(id)).join(" and ") + " from Multi DDNS Manager? The name stays at the provider with its last address.")) return;
			if (editing === id) edit(null);
			return send("ACTION=remove" + id, what, "Removing...");
		case "uninstall":
			if (!confirm("Uninstall Multi DDNS Manager and delete its settings? The router's own DDNS stays as it is.")) return;
			send("ACTION=uninstall", what, "Uninstalling...");
			waiting = "0";
			setTimeout(function() { location.replace(location.href); }, 9000);
	}
}

function code(v) { return encodeURIComponent(v).replace(/[!'()*]/g, function(c) { return "%" + c.charCodeAt(0).toString(16).toUpperCase(); }); }

// Everything on the page at once: the switch, the service being edited, the general settings
function apply() {
	var v = ["ENABLED=" + ($("#mdm_on1").prop("checked") ? 1 : 0)], f = {}, bad = "", d, s, mode, token;
	if (waiting !== null) return;
	if (!st) return message("The status has not been loaded yet. Try again in a moment.", true);
	$.each(GLOBALS, function(i, k) { f[k] = $.trim($id(k).val()); v.push(k + "=" + code(f[k])); });
	if (!/^([0-9]|[12][0-9]|30)$/.test(f.FORCE_DAYS)) bad = "Send again every: enter 0 to 30 days.";
	if (!bad && editing !== null) {
		s = editing === "new" ? null : service(editing);
		$.each(FIELDS, function(i, k) { f[k] = $.trim($id(k).val()); });
		d = PROVIDERS[f.PROVIDER]; mode = $id("mode").val(); token = $id("TOKEN").val();
		f.HOST4 = f.HOST4.toLowerCase();
		f.HOST6 = mode === "split" ? f.HOST6.toLowerCase() : mode === "4" ? "" : f.HOST4;
		if (mode === "6") f.HOST4 = "";
		if (d && !d[1]) f.USERNAME = "";
		if (f.PROVIDER !== "custom") f.URL = f.MATCH = "";
		if (!d) bad = "Select a provider.";
		$.each([f.HOST4, f.HOST6], function(i, h) {
			if (!bad && (h ? !/^[a-z0-9_]([a-z0-9_-]*\.)+[a-z0-9-]+$/.test(h) : mode === "both" || mode === "split" || mode === (i ? "6" : "4"))) bad = "Enter the full host name, such as name.dedyn.io.";
		});
		if (!bad && d[1] === 1 && !f.USERNAME) bad = "Enter the user name.";
		if (!bad && !token && f.PROVIDER !== "custom" && !(s && s.token && s.PROVIDER === f.PROVIDER)) bad = "Enter the " + d[2].replace(/^[A-Z](?=[a-z])/, function(c) { return c.toLowerCase(); }) + ".";
		if (!bad && f.PROVIDER === "custom" && !/^https?:\/\/./.test(f.URL)) bad = "Enter the update URL, starting with https://.";
		v.push("SLOT=" + editing);
		$.each(FIELDS, function(i, k) { v.push(k + "=" + code(f[k])); });
		// A token belongs to its provider
		if (token || !s || s.PROVIDER !== f.PROVIDER) v.push("TOKEN=" + code(token));
	}
	if (bad) return message(bad, true);
	v = v.join(";");
	if (v.length > 2850) return message("That is too much for one request. Shorten the URL.", true);
	send(v, "save", $("#mdm_on1").prop("checked") ? "Saving and updating..." : "Saving...");
}

// After the firmware's own onload has set up the page
if (document.readyState === "complete") start(); else window.addEventListener("load", start);
})();
