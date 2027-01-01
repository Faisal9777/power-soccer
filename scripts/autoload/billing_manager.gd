extends Node

signal entitlement_changed(is_entitled: bool)
signal purchase_finished(success: bool)
signal paywall_requested

const SUB_PRODUCT_ID := "host_monthly"   # must equal PLAY_SUB_PRODUCT_ID on the backend
const SUB_BASE_PLAN_ID := "monthly"      # base plan ID from Play Console
const USER_CANCELED := BillingClient.BillingResponseCode.USER_CANCELED # Play Billing response code for "user backed out"

var entitled := false
var expiry_ms := 0

var _client: BillingClient
var _ready_to_buy := false
var _details_loaded := false
var _buying := false
var _account_id := ""

func _ready() -> void:
	AuthManager.auth_completed.connect(_on_auth_completed)
	if not OS.has_feature("android") or not Engine.has_singleton("GodotGooglePlayBilling"):
		return
	_client = BillingClient.new()
	_client.connected.connect(_on_connected)
	_client.disconnected.connect(func(): _ready_to_buy = false)
	_client.query_product_details_response.connect(_on_product_details)
	_client.query_purchases_response.connect(_on_query_purchases)
	_client.on_purchase_updated.connect(_on_purchase_updated)
	_client.start_connection()

func _on_auth_completed(success: bool, _info: Dictionary) -> void:
	if success and AuthManager.is_google():
		refresh_status()
	else:
		_set_entitled(false, 0)

func _on_connected() -> void:
	_ready_to_buy = true
	_client.query_product_details([SUB_PRODUCT_ID], BillingClient.ProductType.SUBS)

func _on_product_details(result: Dictionary) -> void:
	print("[Billing] product details: ", result) # real price text for the paywall is in here
	_details_loaded = result.response_code == BillingClient.BillingResponseCode.OK

func refresh_status(recover := true) -> void:
	if AuthManager.session_token == "":
		return
	var r := await _api("GET", "/api/billing/status")
	if r.code != 200:
		return
	_account_id = r.data.get("obfuscated_account_id", "")
	_set_entitled(bool(r.data.get("entitled", false)), int(r.data.get("expiry_ms", 0)))
	# paid but the app died before verify? re-send any unverified Play purchase
	if recover and not entitled and _ready_to_buy:
		_client.query_purchases(BillingClient.ProductType.SUBS)

func subscribe() -> bool:
	if OS.is_debug_build():
		return await _debug_subscribe()
	if _buying:
		return false
	if _client == null or not _ready_to_buy or not _details_loaded:
		_alert("Google Play Billing isn't available right now. Make sure the game was installed from Google Play and try again.")
		return false
	_buying = true
	await refresh_status(false) # fetches the obfuscated account id
	if _account_id == "":
		_buying = false
		_alert("Couldn't reach the server. Try again.")
		return false
	_client.set_obfuscated_account_id(_account_id)
	var r: Dictionary = _client.purchase_subscription(SUB_PRODUCT_ID, SUB_BASE_PLAN_ID)
	if r.response_code != BillingClient.BillingResponseCode.OK:
		_buying = false
		_alert("Couldn't open checkout (code %d)." % r.response_code)
		return false
	var ok: bool = await purchase_finished
	return ok

# TEMP: fake purchase for testing. Delete before testing real billing.
func _debug_subscribe() -> bool:
	var token := "test_active_%d" % AuthManager.player_id
	var r := await _api("POST", "/api/billing/verify", {"purchase_token": token})
	print("[Billing] test verify: ", r.code, " ", r.data)
	if r.code == 200 and r.data.get("entitled", false):
		_set_entitled(true, int(r.data.get("expiry_ms", 0)))
		return true
	_alert("Not unlocked (HTTP %d)." % r.code)
	return false

func _on_purchase_updated(result: Dictionary) -> void:
	_buying = false
	var code: int = result.response_code
	if code == BillingClient.BillingResponseCode.OK:
		for p in result.purchases:
			await _handle_purchase(p, true)
	else:
		if code != USER_CANCELED:
			_alert("Purchase failed (code %d)." % code)
		purchase_finished.emit(false)

func _on_query_purchases(result: Dictionary) -> void:
	if result.response_code != BillingClient.BillingResponseCode.OK:
		return
	for p in result.purchases:
		await _handle_purchase(p, false)

func _handle_purchase(p: Dictionary, interactive: bool) -> void:
	if not (SUB_PRODUCT_ID in p.product_ids):
		return
	if p.purchase_state == BillingClient.PurchaseState.PENDING:
		if interactive:
			_alert("Your payment is pending. You'll get access automatically once Google confirms it.")
			purchase_finished.emit(false)
		return
	if p.purchase_state != BillingClient.PurchaseState.PURCHASED:
		return
	if interactive:
		BlockingOverlay.show_overlay("Verifying purchase...")
	var r := await _api("POST", "/api/billing/verify", {"purchase_token": p.purchase_token})
	if interactive:
		BlockingOverlay.hide()
	if r.code == 200 and r.data.get("entitled", false):
		_set_entitled(true, int(r.data.get("expiry_ms", 0)))
		if interactive:
			purchase_finished.emit(true)
	elif interactive:
		_alert("Couldn't verify your purchase yet. If you were charged, restart the game and it will retry automatically.")
		purchase_finished.emit(false)

func _set_entitled(value: bool, exp: int) -> void:
	expiry_ms = exp
	if value != entitled:
		entitled = value
		entitlement_changed.emit(value)

func _api(method: String, path: String, body := {}) -> Dictionary:
	Config.load_config()
	var http := HTTPRequest.new()
	add_child(http)
	var headers := ["Content-Type: application/json", "Authorization: Bearer " + AuthManager.session_token]
	var m := HTTPClient.METHOD_POST if method == "POST" else HTTPClient.METHOD_GET
	var payload := JSON.stringify(body) if m == HTTPClient.METHOD_POST else ""
	var err := http.request(Config.get_value("cloud_server_endpoint") + path, headers, m, payload)
	if err != OK:
		http.queue_free()
		return {"code": 0, "data": {}}
	var res = await http.request_completed
	http.queue_free()
	var parsed = JSON.parse_string((res[3] as PackedByteArray).get_string_from_utf8())
	return {"code": res[1], "data": parsed if parsed is Dictionary else {}}

func open_manage_subscription() -> void:
	if _client != null:
		_client.open_subscriptions_page(SUB_PRODUCT_ID)

func _alert(text: String) -> void:
	var d := AcceptDialog.new()
	d.dialog_text = text
	add_child(d)
	d.confirmed.connect(d.queue_free)
	d.canceled.connect(d.queue_free)
	d.popup_centered()
