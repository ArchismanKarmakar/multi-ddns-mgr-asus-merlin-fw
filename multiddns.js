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
var UNSAVED = "Not saved yet. Press Apply.";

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
var GLOBALS = ["IP4_SOURCE", "IP6_SOURCE", "FORCE_DAYS", "VERIFY_MIN", "FIREWALL"];

var sel, opt;		// the firmware's server list and our entry in it
var st = null;		// last status from the router
var shown = false;	// our part of the page is on
var tab = "services";
var editing = null;	// null, "new", or the number of a service
var waiting = null, waited = 0, action = "";	// the request that is being worked on
var filled = false, dirty = false;	// the general settings are in the form, and changed
var starting = false;	// chosen from the list while it is off: Apply switches it on
var flips = {};		// switches that have been moved and not been confirmed yet
var flipTimer = null;
var form = {};		// general settings that are not plain fields

function $id(id) { return $("#mdm_" + id); }
function esc(s) { return $("<div>").text(s === null || s === undefined ? "" : String(s)).html().replace(/"/g, "&quot;"); }
function message(text, kind) {	// kind: true or "bad", "wait", else good
	$id("msg").attr("class", "mdm-msg mdm-" + (kind === true ? "bad" : kind || "good")).text(text).toggle(!!text);
	if (text && kind !== "wait") $id("msg")[0].scrollIntoView({ block:"nearest" });
}

/* ---- the page ---- */
// Surfaces are translucent and colors come from the firmware's theme, so that it
// fits the standard, ROG and TUF looks
var CSS = ".mdm-off { display:none !important; } tr.mdm-on { display:table-row !important; }" +
"#mdm { --a:#1EA2FF; --good:#4CD38A; --warn:#FFCC00; --bad:#FF8F8F; --text:var(--wrt-text-color,#FFFFFF); --dim:#B9C4C8; --line:rgba(255,255,255,.1); --card:rgba(0,0,0,.24); --mono:Consolas,'Lucida Console',monospace; margin-top:14px; color:var(--text); font:13px/1.5 Arial,Helvetica,sans-serif; text-align:left; }" +
"#mdm.rog { --a:#E0183A; } #mdm.tuf { --a:#D0982C; }" +
"#mdm * { box-sizing:border-box; } #mdm p { margin:0; }" +
"#mdm button { font:inherit; color:inherit; background:none; border:0; padding:0; margin:0; cursor:pointer; }" +
"#mdm button:focus-visible, #mdm input:focus-visible, #mdm select:focus-visible { outline:2px solid var(--a); outline-offset:2px; }" +
"#mdm button:disabled { opacity:.45; cursor:default; }" +
".mdm-dim { color:var(--dim); } .mdm-mono { font-family:var(--mono); font-size:13px; overflow-wrap:anywhere; }" +
".mdm-good { color:var(--good); } .mdm-warn { color:var(--warn); } .mdm-bad { color:var(--bad); } .mdm-wait { color:var(--dim); }" +
/* head */
".mdm-head { background:var(--card); border:1px solid var(--line); border-radius:10px; padding:18px 20px; }" +
".mdm-top { display:flex; align-items:center; gap:16px; } .mdm-top > div { flex:1; min-width:0; }" +
".mdm-title { font-size:18px; font-weight:bold; line-height:1.3; }" +
"#mdm_sum { margin-top:3px; }" +
".mdm-addr { display:flex; flex-wrap:wrap; gap:6px 28px; margin-top:14px; padding-top:12px; border-top:1px solid var(--line); } .mdm-addr b { font-weight:normal; color:var(--dim); margin-right:8px; }" +
/* switch */
"#mdm .mdm-sw { flex:none; position:relative; width:46px; height:26px; border-radius:13px; background:#6C787D; transition:background .2s; }" +
"#mdm .mdm-sw:before { content:''; position:absolute; left:3px; top:3px; width:20px; height:20px; border-radius:50%; background:#FFFFFF; box-shadow:0 1px 3px rgba(0,0,0,.4); transition:transform .2s; }" +
"#mdm .mdm-sw[aria-checked=true] { background:var(--a); } #mdm .mdm-sw[aria-checked=true]:before { transform:translateX(20px); }" +
"#mdm .mdm-sw.mdm-busy:before { animation:mdm-beat .8s ease-in-out infinite alternate; } @keyframes mdm-beat { to { opacity:.45; } }" +
"@media (prefers-reduced-motion:reduce) { #mdm * { transition:none !important; animation:none !important; } }" +
/* tabs */
".mdm-tabs { display:flex; align-items:center; gap:4px; margin:16px 0 12px; border-bottom:1px solid var(--line); }" +
"#mdm .mdm-tab { padding:9px 14px; color:var(--dim); border-bottom:2px solid transparent; margin-bottom:-1px; } #mdm .mdm-tab:hover { color:var(--text); }" +
"#mdm .mdm-tab[aria-selected=true] { color:var(--text); font-weight:bold; border-color:var(--a); }" +
".mdm-tabs span { flex:1; }" +
/* buttons */
"#mdm .mdm-btn { padding:8px 16px; border-radius:6px; background:rgba(255,255,255,.12); white-space:nowrap; } #mdm .mdm-btn:hover:enabled { background:rgba(255,255,255,.2); }" +
"#mdm .mdm-main { background:var(--a); color:#FFFFFF; font-weight:bold; } #mdm .mdm-main:hover:enabled { background:var(--a); filter:brightness(1.12); }" +
"#mdm .mdm-link { color:var(--dim); padding:3px 0; } #mdm .mdm-link:hover:enabled { color:var(--text); text-decoration:underline; }" +
/* services */
".mdm-card { background:var(--card); border:1px solid var(--line); border-radius:10px; padding:14px 18px; margin-bottom:10px; }" +
".mdm-who { display:flex; align-items:center; gap:14px; } .mdm-who > div { flex:1; min-width:0; } .mdm-name { font-size:14px; font-weight:bold; overflow-wrap:anywhere; }" +
".mdm-pill { flex:none; display:inline-flex; align-items:center; gap:7px; font-size:12px; white-space:nowrap; } .mdm-pill:before { content:''; width:8px; height:8px; border-radius:50%; background:currentColor; }" +
".mdm-recs { display:grid; grid-template-columns:2fr 3fr; gap:12px 24px; margin:12px 0 0 60px; } .mdm-recs > div { min-width:0; } .mdm-recs small { display:block; font-size:12px; color:var(--dim); }" +
".mdm-err { margin:10px 0 0 60px; color:var(--bad); overflow-wrap:anywhere; }" +
".mdm-acts { display:flex; gap:18px; margin:10px 0 0 60px; font-size:12px; }" +
".mdm-idle .mdm-name, .mdm-idle .mdm-host { opacity:.6; }" +
".mdm-foot { display:flex; gap:10px; align-items:center; margin-top:14px; }" +
/* fields */
".mdm-row { display:grid; grid-template-columns:210px 1fr; gap:6px 20px; align-items:center; padding:12px 0; border-top:1px solid var(--line); } .mdm-row:first-child { border-top:0; }" +
".mdm-row > div { min-width:0; } .mdm-row small { display:block; margin-top:5px; font-size:12px; color:var(--dim); overflow-wrap:anywhere; }" +
"#mdm .mdm-in { width:100%; max-width:380px; height:34px; padding:0 10px; margin:0; border:1px solid rgba(255,255,255,.22); border-radius:6px; background:rgba(0,0,0,.28); color:var(--text); font:13px Arial,Helvetica,sans-serif; } #mdm .mdm-in::placeholder { color:#A3AFB4; }" +
"#mdm select.mdm-in { width:auto; min-width:200px; } #mdm select.mdm-in option { background:#2F3A3E; color:#FFFFFF; } #mdm .mdm-num { width:64px; }" +
".mdm-h { font-size:15px; font-weight:bold; margin-bottom:4px; } .mdm-sub { color:var(--dim); max-width:62em; }" +
/* tools */
".mdm-tool { display:flex; align-items:center; gap:20px; padding:12px 0; border-top:1px solid var(--line); } .mdm-h + .mdm-tool { border-top:0; } #mdm .mdm-tool p { flex:1; color:var(--dim); } #mdm .mdm-tool .mdm-btn { width:140px; flex:none; }" +
"#mdm_report { padding:4px 0 14px; } .mdm-item { display:grid; grid-template-columns:20px 1fr; gap:0 8px; padding:3px 0; overflow-wrap:anywhere; }" +
/* rest */
"#mdm_history { margin:0; padding:12px 14px; max-height:360px; overflow:auto; white-space:pre-wrap; overflow-wrap:anywhere; background:var(--card); border:1px solid var(--line); border-radius:10px; font:12px/1.7 var(--mono); color:var(--text); }" +
".mdm-msg { margin-top:14px; padding:10px 14px; border-radius:6px; background:var(--card); border:1px solid currentColor; font-weight:bold; overflow-wrap:anywhere; } .mdm-msg.mdm-wait { border-color:var(--line); font-weight:normal; }" +
"#mdm_note { margin-top:5px; color:var(--wrt-badge-warning-color,#FFCC00); } #mdm_note a { text-decoration:underline; cursor:pointer; color:inherit; }" +
"@media (max-width:640px) { .mdm-recs, .mdm-row { grid-template-columns:1fr; } .mdm-recs, .mdm-err, .mdm-acts { margin-left:0; } .mdm-tabs, .mdm-acts, .mdm-foot { flex-wrap:wrap; } }";

function sw(attr, on, label, busy) {
	return '<button type="button" role="switch" class="mdm-sw' + (busy ? " mdm-busy" : "") + '" ' + attr + ' aria-checked="' + !!on + '" aria-label="' + esc(label) + '"></button>';
}
function btn(what, label, cls, id) { return '<button type="button" class="mdm-act ' + (cls || "mdm-btn") + '" data-do="' + what + '"' + (id ? ' data-id="' + id + '"' : "") + ">" + label + "</button>"; }
function row(id, label, content, hint) {
	return '<div class="mdm-row" id="mdm_r_' + id + '"><label id="mdm_l_' + id + '" for="mdm_' + id + '">' + label + "</label><div>" + content + (hint ? "<small>" + hint + "</small>" : "") + "</div></div>";
}
function text(id, max, cls, type) {
	return '<input type="' + (type || "text") + '" id="mdm_' + id + '" class="mdm-in ' + (cls || "") + '" maxlength="' + max + '" autocomplete="' + (type ? "new-password" : "off") + '" autocorrect="off" autocapitalize="off" spellcheck="false">';
}
function list(id, options) {
	return '<select id="mdm_' + id + '" class="mdm-in">' + $.map(options, function(o) { return '<option value="' + o[0] + '">' + o[1] + "</option>"; }).join("") + "</select>";
}
function tool(what, label, text) { return '<div class="mdm-tool"><p>' + text + "</p>" + btn(what, label) + "</div>"; }
function pane(id, content) { return '<div id="mdm_p_' + id + '" role="tabpanel" style="display:none;">' + content + "</div>"; }

function build() {
	var providers = [["", "Select a provider"]], theme = $("#ddns_copy").hasClass("rog") ? "rog" : $("#ddns_copy").hasClass("tuf") ? "tuf" : "";
	$.each(PROVIDERS, function(k, p) { providers.push([k, p[0]]); });
	return '<div id="mdm" class="mdm-off ' + theme + '">' +
	'<div class="mdm-head"><div class="mdm-top"><div><div class="mdm-title">Multi DDNS Manager</div><p id="mdm_sum" class="mdm-dim">Loading...</p></div>' + sw('id="mdm_on" disabled', false, "Multi DDNS Manager") + "</div>" +
		'<div class="mdm-addr"><div><b>IPv4</b><span id="mdm_ip4" class="mdm-mono"></span></div><div><b>IPv6</b><span id="mdm_ip6" class="mdm-mono"></span></div></div></div>' +
	'<div class="mdm-tabs" role="tablist">' + $.map([["services", "Services"], ["protect", "Protection"], ["settings", "Settings"], ["tools", "Tools"], ["log", "Log"]], function(t) {
		return '<button type="button" role="tab" class="mdm-tab" data-tab="' + t[0] + '">' + t[1] + "</button>"; }).join("") +
		"<span></span>" + btn("refresh", "Refresh", "mdm-link") + "</div>" +
	pane("services", '<div id="mdm_list"><div id="mdm_rows"></div><div class="mdm-foot">' + btn("add", "Add service", "mdm-btn mdm-main") + btn("update", "Send all now") + "</div></div>" +
		'<div id="mdm_form" class="mdm-card" style="display:none;"><div class="mdm-h" id="mdm_formTitle"></div><div>' +
		row("PROVIDER", "Provider", list("PROVIDER", providers), '<span id="mdm_hint"></span>') +
		row("mode", "Use it for", list("mode", [["both", "IPv4 and IPv6, one name"], ["split", "IPv4 and IPv6, a name each"], ["4", "IPv4 only"], ["6", "IPv6 only"]])) +
		row("HOST4", "Host name", text("HOST4", 253)) +
		row("HOST6", "Host name for IPv6", text("HOST6", 253)) +
		row("USERNAME", "User name", text("USERNAME", 200)) +
		row("TOKEN", "Token", text("TOKEN", 400, "", "password")) +
		row("URL", "Update URL", text("URL", 900), "Use {host}, {ip4}, {ip6}, {user} and {token}. Example: https://example.com/update?host={host}&amp;ip={ip4}&amp;key={token}") +
		row("MATCH", "Answer if it worked", text("MATCH", 200), "Such as good|nochg. Empty: any success") +
		'</div><div class="mdm-foot">' + btn("save", "Save service", "mdm-btn mdm-main") + btn("cancel", "Cancel") + "</div></div>") +
	pane("protect", '<div class="mdm-card"><div class="mdm-who"><div><div class="mdm-name">DDNS firewall</div><div class="mdm-sub">Only for the connections that Multi DDNS Manager makes itself. The router\'s own firewall, ASUS DDNS and all other traffic are not touched.</div></div>' +
		sw('id="mdm_FIREWALL"', false, "DDNS firewall") + '</div><div style="margin-top:10px;">' +
		row("fwstate", "Status", '<span id="mdm_fwstate"></span>') +
		row("fwout", "Out", "HTTPS to public addresses", "Everything else is dropped, also a provider\'s name that suddenly leads to a private address") +
		row("fwin", "In", "Answers to these connections", "Multi DDNS Manager itself opens no port") +
		row("https", "Encryption", "TLS 1.2 or newer, certificates are checked", "Tokens are never sent in the clear, shown again, or written to the log") + "</div></div>") +
	pane("settings", '<div class="mdm-card">' +
		row("IP4_SOURCE", "IPv4 address from", list("IP4_SOURCE", [["auto", "Automatic"], ["wan", "WAN connection"], ["web", "Ask a web service"]]), "Automatic asks a web service only behind another router") +
		row("IP6_SOURCE", "IPv6 address from", list("IP6_SOURCE", [["auto", "Automatic"], ["lan", "LAN side of the router"], ["wan", "WAN connection"]])) +
		row("VERIFY_MIN", "Check the DNS every", text("VERIFY_MIN", 2, "mdm-num") + " minutes", "Looks up every name, and sends it again if the answer is wrong. 5 to 60") +
		row("FORCE_DAYS", "Send again every", text("FORCE_DAYS", 2, "mdm-num") + " days without a change", "So that free names do not expire. 0: never") + "</div>") +
	pane("tools", '<div class="mdm-card"><div class="mdm-h">Maintenance</div>' +
		tool("doctor", "Check", "Looks at the daemon, the firewall rules, the connection and every service, and says what is wrong") +
		'<div id="mdm_report" style="display:none;"></div>' +
		tool("checkupdate", "Check for update", 'Installed: version <span id="mdm_version"></span>') +
		tool("selfupdate", "Update", "Installs the latest version from GitHub. Settings are kept") +
		tool("refresh", "Refresh", "Reads the status again. It is also read every 30 seconds while this page is open") +
		tool("update", "Send all", "Sends every address to every service again, even if nothing has changed") +
		tool("restart", "Restart", "Starts the daemon and its firewall rules again") + "</div>" +
		'<div class="mdm-card"><div class="mdm-h">Reset and remove</div>' +
		tool("reset", "Reset", "Deletes all services and settings of Multi DDNS Manager and switches it off. ASUS DDNS stays as it is") +
		tool("uninstall", "Uninstall", "Removes Multi DDNS Manager from the router. ASUS DDNS stays as it is") + "</div>") +
	pane("log", '<pre id="mdm_history"></pre><div class="mdm-foot">' + btn("clearlog", "Clear log") + "</div>") +
	'<div id="mdm_msg" role="status" style="display:none;"></div></div>';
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
	// Choosing it means using it. Nothing happens before Apply.
	starting = !!st && st.settings.ENABLED !== "1";
	if (st) { if (!filled) fillForm(); draw(); }
}

function leave() {
	shown = starting = false;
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

// ASUS DDNS on or off: moves the firmware's own switch on the firmware's own page
// and presses the firmware's Apply. Everything it does then, it does itself.
function switchRouter(on) {
	if (on && !st.asus.name) { openRouter(); return; }	// has to be registered first
	if (!on && !confirm("Switch ASUS DDNS off? " + st.asus.name + " is then no longer updated, and the ASUS Router app and VPN clients that use this name may not find the router any more. The registration stays.")) return;
	openRouter();
	if (!on) {
		if ($("#radio_ddns_enable").length) $("#radio_ddns_enable").trigger("click");
		else $('input[name="ddns_enable_x"][value="0"]').trigger("click");
	}
	// The firmware loads the page again when it is done. Come back here then.
	try { sessionStorage.setItem("multiddns_view", "manager"); } catch (e) {}
	(window.apply_eula_check || window.applyRule)();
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
	$("#mdm").on("click", "[data-do]", function() { if (waiting === null) run($(this).data("do"), $(this).data("id")); })
		.on("click", ".mdm-tab", function() { show($(this).data("tab")); })
		.on("click", "[data-flip]", function() { flip(String($(this).data("flip"))); })
		// The Enter key would send the firmware's form
		.on("keydown", "input", function(e) { if (e.which === 13) { e.preventDefault(); apply(); } });
	$id("on").on("click", function() { if (starting) { starting = false; draw(); } else flip("all"); });
	$id("FIREWALL").on("click", function() { form.FIREWALL = form.FIREWALL === "1" ? "0" : "1"; changed(); });
	$id("p_settings").on("input change", ".mdm-in", changed);
	show("services");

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
			var first = st === null, view = "";
			st = d;
			if (waiting !== null) {
				if (!d.result || d.result.req !== waiting) return again();
				answered(d.result);
			}
			if (first) {
				try { view = sessionStorage.getItem("multiddns_view"); } catch (e) {}
				if (shown || view === "manager" || (d.settings.ENABLED === "1" && view !== "router")) enter();
				if (view === "manager") starting = false;
			}
			draw();
			flush();
		},
		error: function() {
			if (waiting !== null) return again();
			if (st === null) send("ACTION=refresh", "refresh", "");	// nothing there yet: ask for it
		}
	});
}

function again() {
	if (++waited > 75) {
		flips = {};
		done(); if (st) draw();
		return message("No answer from the router yet. Check the system log, then reload this page.", true);
	}
	setTimeout(load, 1500);
}
function done() { waiting = null; busy(false); }
function busy(on) { $("#mdm .mdm-act, .apply_gen .button_gen").prop("disabled", on); }

function answered(r) {
	var what = action, bad;
	done();
	if (what === "flip") $.each(flips, function(k, f) { if (f.sent) delete flips[k]; });
	if (r.error) return message((what === "save" ? "Not saved: " : "") + r.error, true);
	switch (what) {
		case "save":
			starting = false; fillForm(); edit(null);
			if (r.provider) message("Saved, but the provider was not updated: " + r.provider, true);
			else message(st.settings.ENABLED === "1" ? "Saved and applied." : "Saved. Multi DDNS Manager is off.");
			break;
		case "update":
			bad = $.grep(st.services, function(s) { return isOn(s) && s.error; }).length;
			message(bad ? bad + " of " + st.services.length + " services could not be updated, see the list." : "Everything was sent again.", !!bad);
			break;
		case "send": message(r.provider || "Sent again.", !!r.provider); break;
		case "remove": message("Service removed."); break;
		case "doctor": message(""); report(); break;
		case "checkupdate": message(r.report, /latest/.test(r.report) ? "good" : "wait"); break;
		case "restart": message(r.provider || "Restarted.", !!r.provider); break;
		case "reset": starting = false; fillForm(); edit(null); message("Everything is back to the defaults, and off."); break;
		case "selfupdate":
			message(r.report + " Loading the page again...");
			setTimeout(function() { location.reload(); }, 3000);
			break;
		default: message(dirty ? UNSAVED : "", "wait");
	}
}

// What the check has found
function report() {
	$.ajax({ url:"/user/multiddns/report.json", dataType:"json", cache:false, timeout:8000,
		success: function(d) {
			var bad = $.grep(d.items, function(x) { return !x.ok; }).length, plain = d.title + "\n";
			$id("report").html($.map(d.items, function(x) {
				plain += (x.ok ? "ok   " : "NO   ") + x.what + (x.ok ? "" : ": " + x.hint) + "\n";
				return '<div class="mdm-item"><span class="mdm-' + (x.ok ? 'good">&#10003;' : 'bad">&#10007;') + "</span><div>" + esc(x.what) + (x.ok ? "" : '<div class="mdm-bad">' + esc(x.hint) + "</div>") + "</div></div>";
			}).join("") + '<div style="margin-top:8px;">' + btn("copy", "Copy report", "mdm-link") + "</div>").data("plain", plain).show();
			message(bad ? bad + (bad === 1 ? " thing needs" : " things need") + " attention, see the list." : "Everything is in order.", !!bad);
		},
		error: function() { message("The report could not be read. Try again.", true); } });
}
function copyReport() {
	var t = $("<textarea>").val($id("report").data("plain")).appendTo("#mdm"), ok;
	t[0].select();
	try { ok = document.execCommand("copy"); } catch (e) {}
	t.remove();
	message(ok ? "Copied." : "This browser does not allow copying.", !ok);
}

/* ---- switches ---- */
// They work at once. Moving several quickly makes one request.
function isOn(s) { return val(s, "ON") !== "0"; }
function flip(id) {
	var now;
	if (!st) return;
	if (id === "asus") { if (waiting === null) switchRouter(st.asus.on !== 1); return; }
	now = flips[id] ? flips[id].on : id === "all" ? st.settings.ENABLED === "1" : isOn(service(+id));
	flips[id] = { on:!now };
	draw();
	clearTimeout(flipTimer); flipTimer = setTimeout(flush, 500);
}
function flush() {
	var v = [];
	if (waiting !== null) return;
	$.each(flips, function(k, f) { f.sent = true; v.push((k === "all" ? "ENABLED=" : "S" + k + "_ON=") + (f.on ? 1 : 0)); });
	if (v.length) send(v.join(";"), "flip", "");
}

/* ---- drawing ---- */
function show(t) {
	tab = t;
	$("#mdm .mdm-tab").each(function() { $(this).attr("aria-selected", $(this).data("tab") === t); });
	$("#mdm [role=tabpanel]").hide();
	$id("p_" + t).show();
}
function changed() { dirty = true; drawSettings(); message(UNSAVED, "wait"); }
function fillForm() {
	filled = true; dirty = false;
	$.each(GLOBALS, function(i, k) { form[k] = st.settings[k]; $id(k).filter(".mdm-in").val(st.settings[k]); });
	drawSettings();
}
function drawSettings() { $id("FIREWALL").attr("aria-checked", form.FIREWALL === "1"); }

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
function val(s, k) { return decodeURIComponent(s[k] || ""); }
function names(s) { var a = val(s, "HOST4"), b = val(s, "HOST6"); return a && b && a !== b ? [a, b] : [a || b]; }

// What the DNS says about one address: good, wrong, or wait if it cannot be told
function check(dns, ip, proxied) { return proxied ? "good" : !dns || !ip ? "wait" : full(dns) === full(ip) ? "good" : "wrong"; }
function record(name, dns, ip, sent, proxied) {
	var c = check(dns, ip, proxied), v = !dns ? "Not checked yet" : dns === "none" ? "No record" : dns;
	return "<div><small>" + name + "</small>" +
		'<div class="' + (dns && dns !== "none" ? "mdm-mono" : "mdm-dim") + '">' + esc(v) + "</div><small>" +
		(proxied ? "Behind the Cloudflare proxy" : c === "good" ? '<span class="mdm-good">Correct</span>' : c === "wrong" ? '<span class="mdm-warn">Not this router\'s address</span>' : "") +
		(sent === undefined ? "" : (proxied || c !== "wait" ? ", " : "") + (sent ? "sent " + when(sent) : "not sent yet")) + "</small></div>";
}
function pill(kind) {
	var p = { good:["good", "Up to date"], wrong:["warn", "Not right yet"], wait:["wait", "Checking"], bad:["bad", "Failing"], off:["wait", "Off"] }[kind];
	return '<span class="mdm-pill mdm-' + p[0] + '">' + p[1] + "</span>";
}
function worst(c) { return $.inArray("wrong", c) >= 0 ? "wrong" : $.inArray("good", c) >= 0 ? "good" : "wait"; }

function draw() {
	var all = flips.all ? flips.all.on : st.settings.ENABLED === "1", a = st.asus, out = "", ok = 0, used = 0, asus = !a.server || a.server.indexOf("WWW.ASUS.COM") === 0, c, sum, fw;
	if (!shown) return note();
	// ASUS DDNS
	c = !a.on ? "off" : !a.name ? "wait" : check(a.dns4, st.ip4);
	if (a.on && a.name) { used++; if (c === "good") ok++; }
	out += '<div class="mdm-card' + (a.on ? "" : " mdm-idle") + '"><div class="mdm-who">' + sw('data-flip="asus"', a.on, "ASUS DDNS") +
		'<div><div class="mdm-name">' + (asus ? "ASUS DDNS" : esc(a.server)) + '</div><div class="mdm-dim mdm-host">' + (esc(a.name) || "Not set up yet") + "</div></div>" + pill(c) + "</div>";
	if (a.on && a.name) out += '<div class="mdm-recs">' + record("IPv4", a.dns4, st.ip4) +
		(a.ipv6 === "1" ? record("IPv6", a.dns6, "") : '<div><small>IPv6</small><div class="mdm-dim">Off in its settings</div></div>') + "</div>";
	out += '<div class="mdm-acts"><span class="mdm-dim" style="flex:1;">Run by the router itself, unchanged</span>' + btn("router", "ASUS settings", "mdm-link") + "</div></div>";
	// the others
	$.each(st.services, function(i, s) {
		var on = flips[s.id] ? flips[s.id].on : isOn(s), live = on && all, p = PROVIDERS[s.PROVIDER] || [s.PROVIDER], c4, c6, k;
		c4 = s.HOST4 ? check(s.dns4, st.ip4, s.proxied) : ""; c6 = s.HOST6 ? check(s.dns6, st.ip6, s.proxied) : "";
		k = !live ? "off" : s.error ? "bad" : worst([c4, c6]);
		if (live) { used++; if (k === "good") ok++; }
		out += '<div class="mdm-card' + (live ? "" : " mdm-idle") + '"><div class="mdm-who">' + sw('data-flip="' + s.id + '"', on, p[0] + " " + names(s).join(", "), flips[s.id]) +
			'<div><div class="mdm-name">' + esc(p[0]) + '</div><div class="mdm-dim mdm-host">' + $.map(names(s), esc).join("<br>") + "</div></div>" + pill(k) + "</div>";
		if (live) out += '<div class="mdm-recs">' + (s.HOST4 ? record("IPv4", s.dns4, st.ip4, s.time4, s.proxied) : '<div><small>IPv4</small><div class="mdm-dim">Not used</div></div>') +
			(s.HOST6 ? record("IPv6", s.dns6, st.ip6, s.time6, s.proxied) : '<div><small>IPv6</small><div class="mdm-dim">Not used</div></div>') + "</div>";
		if (live && s.error) out += '<div class="mdm-err">' + esc(s.error) + ". It is tried again automatically.</div>";
		out += '<div class="mdm-acts">' + btn("edit", "Edit", "mdm-link", s.id) + (live ? btn("send", "Send now", "mdm-link", s.id) : "") + btn("remove", "Remove", "mdm-link", s.id) + "</div></div>";
	});
	if (!st.services.length) out += '<div class="mdm-card mdm-dim">Add one or two services, so that there is always a name that works, even if ASUS DDNS does not.</div>';
	// Keeps the keyboard where it was
	c = $(document.activeElement).closest("#mdm_rows [data-flip]").data("flip");
	$id("rows").html(out);
	if (c !== undefined) $("#mdm_rows [data-flip='" + c + "']").trigger("focus");

	$id("on").prop("disabled", false).attr("aria-checked", all || starting).toggleClass("mdm-busy", !!flips.all);
	sum = starting ? ["warn", "Not started yet. Press Apply."] : !all ? ["dim", "Off. ASUS DDNS works as always."] : !st.running ? ["bad", "Not running. It is started again within a minute."] : !st.ip4 && !st.ip6 ? ["warn", "Waiting for an internet connection"] :
		!used ? ["warn", "No service is switched on"] : ok === used ? ["good", used === 1 ? "1 name is up to date. A second one would be a backup." : "All " + used + " names are up to date"] : ["warn", ok + " of " + used + " names are up to date"];
	$id("sum").attr("class", "mdm-" + sum[0]).text(sum[1]);
	$id("ip4").text(all && st.ip4 || "-"); $id("ip6").text(all && st.ip6 || "-");
	$("#mdm [data-do=add]").prop("disabled", waiting !== null || st.services.length >= MAX);
	$("#mdm [data-do=update]").toggle(all && st.services.length > 0);
	$("#mdm .mdm-act").not("[data-do=add]").prop("disabled", waiting !== null);

	fw = !all || st.settings.FIREWALL !== "1" ? ["dim", "Off"] : {
		on:["good", "On" + (+st.fw.dropped ? ". " + st.fw.dropped + " packets dropped" : "")],
		failed:["bad", "The rules could not be added. Updates work without them."],
		unsupported:["bad", "Not possible on this router. Updates work without it."] }[st.fw.state] || ["dim", "Starting"];
	$id("version").text(st.version);
	$id("fwstate").attr("class", "mdm-" + fw[0]).text(fw[1]);
	$id("history").text(st.history.slice().reverse().join("\n") || "Nothing yet");
	note();
}

/* ---- a service ---- */
function service(id) { return $.grep(st.services, function(s) { return s.id === id; })[0]; }

function edit(id) {
	var s = id === null || id === "new" ? null : service(id), a, b;
	editing = id;
	$id("form").toggle(id !== null);
	$id("list").toggle(id === null);
	if (id === null) return;
	$id("formTitle").text(s ? "Edit service" : "New service");
	$.each(FIELDS, function(i, k) { $id(k).val(s ? val(s, k) : ""); });
	$id("TOKEN").val("");
	a = $id("HOST4").val(); b = $id("HOST6").val();
	$id("mode").val(!s || a === b ? "both" : !b ? "4" : !a ? "6" : "split");
	if (s && !a) $id("HOST4").val(b);
	message("");
	drawForm();
	$id("PROVIDER").trigger("focus");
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
	if (what !== "flip") message(info, "wait");
	$.ajax({ url:"/start_apply.htm", type:"POST", dataType:"text",
		data:{ current_page:"Advanced_ASUSDDNS_Content.asp", next_page:"Advanced_ASUSDDNS_Content.asp", modified:"0", action_mode:"apply",
			action_wait:"0", action_script:"start_multiddns", amng_custom:JSON.stringify(all) },
		complete: function() { setTimeout(load, 1200); } });
}

function run(what, id) {
	switch (what) {
		case "router": return openRouter();
		case "add": return edit("new");
		case "edit": return edit(id);
		case "cancel": message(""); return edit(null);
		case "save": return apply();
		case "refresh": return send("ACTION=refresh", what, "Reading the status...");
		case "update": return send("ACTION=sendall", what, "Sending everything again, this takes a few seconds...");
		case "send": return send("ACTION=send" + id, what, "Sending again...");
		case "doctor": $id("report").hide(); return send("ACTION=doctor", what, "Checking, this takes a few seconds...");
		case "copy": return copyReport();
		case "checkupdate": return send("ACTION=checkupdate", what, "Asking GitHub...");
		case "restart": return send("ACTION=restart", what, "Restarting...");
		case "reset":
			if (!confirm("Delete all services and settings of Multi DDNS Manager, and switch it off? The names stay at the providers. ASUS DDNS stays as it is.")) return;
			return send("ACTION=reset", what, "Resetting...");
		case "clearlog": return send("ACTION=clearlog", what, "Clearing...");
		case "selfupdate":
			if (!confirm("Download the latest version from GitHub and install it?")) return;
			return send("ACTION=update", what, "Updating, this can take a minute...");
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
	var on, v = [], f = {}, bad = "", d, s, mode, token;
	if (waiting !== null) return;
	if (!st) return message("The status has not been loaded yet. Try again in a moment.", true);
	on = starting || (flips.all ? flips.all.on : st.settings.ENABLED === "1");
	v.push("ENABLED=" + (on ? 1 : 0));
	$.each(flips, function(k, p) { if (k !== "all") v.push("S" + k + "_ON=" + (p.on ? 1 : 0)); });
	$.each(GLOBALS, function(i, k) { f[k] = $id(k).is(".mdm-in") ? $.trim($id(k).val()) : form[k]; v.push(k + "=" + code(f[k])); });
	$.each([["VERIFY_MIN", 5, 60, "Check the DNS every"], ["FORCE_DAYS", 0, 30, "Send again every"]], function(i, n) {
		if (!bad && (!/^[0-9]{1,2}$/.test(f[n[0]]) || +f[n[0]] < n[1] || +f[n[0]] > n[2])) bad = n[3] + ": enter " + n[1] + " to " + n[2] + ".";
	});
	if (bad) show("settings");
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
		if (!bad && f.PROVIDER === "custom" && !/^https:\/\/./.test(f.URL)) bad = "Enter the update URL, starting with https://.";
		if (bad) show("services");
		v.push("SLOT=" + editing);
		if (!s) v.push("ON=1");
		$.each(FIELDS, function(i, k) { v.push(k + "=" + code(f[k])); });
		// A token belongs to its provider
		if (token || !s || s.PROVIDER !== f.PROVIDER) v.push("TOKEN=" + code(token));
	}
	if (bad) return message(bad, true);
	v = v.join(";");
	if (v.length > 2850) return message("That is too much for one request. Shorten the URL.", true);
	flips = {}; clearTimeout(flipTimer);
	send(v, "save", on ? "Saving and updating..." : "Saving...");
}

// After the firmware's own onload has set up the page
if (document.readyState === "complete") start(); else window.addEventListener("load", start);
})();
