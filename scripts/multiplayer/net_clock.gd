extends RefCounted
class_name NetClock

## NTP-style client clock synchronizer and adaptive jitter-buffer controller.
## Estimates smoothed RTT, network jitter, and continuous server time so remote
## entity interpolation never depends on bursty UDP packet arrival times.

const MAX_SAMPLES: int = 16
const MIN_INTERP_DELAY_MS: float = 45.0
const MAX_INTERP_DELAY_MS: float = 220.0
const SNAPSHOT_INTERVAL_MS: float = 1000.0 / 60.0

var has_sync: bool = false
var rtt_ms: float = 60.0
var min_rtt_ms: float = 60.0
var jitter_ms: float = 8.0
var clock_offset_ms: float = 0.0
var target_offset_ms: float = 0.0
var interp_delay_ms: float = 75.0
var snapshot_interval_ms: float = SNAPSHOT_INTERVAL_MS

var _samples: Array[Dictionary] = []
var _last_rtt_ms: float = -1.0
var _last_snapshot_server_time_ms: int = -1
var _last_snapshot_recv_ms: int = -1
var _packet_jitter_ms: float = 4.0

func reset() -> void:
	has_sync = false
	rtt_ms = 60.0
	min_rtt_ms = 60.0
	jitter_ms = 8.0
	clock_offset_ms = 0.0
	target_offset_ms = 0.0
	interp_delay_ms = 75.0
	_samples.clear()
	_last_rtt_ms = -1.0
	_last_snapshot_server_time_ms = -1
	_last_snapshot_recv_ms = -1
	_packet_jitter_ms = 4.0

func record_pong(client_send_ms: int, server_time_ms: int, now_ms: int = -1) -> void:
	if now_ms < 0:
		now_ms = Time.get_ticks_msec()
	var sample_rtt := float(maxi(0, now_ms - client_send_ms))
	# Ignore extreme outliers (e.g., OS pause / app backgrounded)
	if sample_rtt > 2000.0:
		return

	var raw_offset := float(server_time_ms) - (float(client_send_ms) + sample_rtt * 0.5)
	_samples.append({
		"rtt": sample_rtt,
		"offset": raw_offset,
	})
	while _samples.size() > MAX_SAMPLES:
		_samples.pop_front()

	# Smooth RTT & RFC 3550-style inter-sample jitter
	if _last_rtt_ms < 0.0:
		rtt_ms = sample_rtt
		jitter_ms = 4.0
	else:
		var d := absf(sample_rtt - _last_rtt_ms)
		jitter_ms += (d - jitter_ms) * 0.25
		rtt_ms += (sample_rtt - rtt_ms) * 0.2
	_last_rtt_ms = sample_rtt

	# Select offset from the lowest-RTT samples (least queuing asymmetry!)
	var sorted := _samples.duplicate()
	sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["rtt"]) < float(b["rtt"])
	)
	min_rtt_ms = float(sorted[0]["rtt"])

	var keep := maxi(1, mini(sorted.size(), maxi(1, sorted.size() / 2)))
	var sum_offset := 0.0
	for i in range(keep):
		sum_offset += float(sorted[i]["offset"])
	target_offset_ms = sum_offset / float(keep)

	if not has_sync:
		clock_offset_ms = target_offset_ms
		has_sync = true
	else:
		# Snap only if wildly desynced (>250ms); otherwise slew smoothly in update()
		if absf(target_offset_ms - clock_offset_ms) > 250.0:
			clock_offset_ms = target_offset_ms

	_recompute_interp_delay()

func observe_snapshot(server_time_ms: int, now_ms: int = -1) -> void:
	if now_ms < 0:
		now_ms = Time.get_ticks_msec()

	# Bootstrap clock offset immediately from first snapshot before first pong arrives
	if not has_sync:
		clock_offset_ms = float(server_time_ms) - float(now_ms)
		target_offset_ms = clock_offset_ms
		has_sync = true

	if _last_snapshot_server_time_ms >= 0 and server_time_ms > _last_snapshot_server_time_ms:
		var srv_dt := float(server_time_ms - _last_snapshot_server_time_ms)
		var loc_dt := float(now_ms - _last_snapshot_recv_ms)
		if srv_dt > 0.0 and srv_dt < 500.0 and loc_dt >= 0.0 and loc_dt < 500.0:
			var transit_delta := absf(loc_dt - srv_dt)
			# React quickly upward to bursts, relax gently downward when smooth
			var rate := 0.25 if transit_delta > _packet_jitter_ms else 0.05
			_packet_jitter_ms += (transit_delta - _packet_jitter_ms) * rate
			_recompute_interp_delay()

	if server_time_ms > _last_snapshot_server_time_ms:
		_last_snapshot_server_time_ms = server_time_ms
		_last_snapshot_recv_ms = now_ms

func update(delta: float) -> void:
	if not has_sync:
		return
	# Smoothly slew clock offset toward target (never causes render-time jumps)
	var slew_alpha := 1.0 - exp(-2.5 * maxf(delta, 0.0))
	clock_offset_ms += (target_offset_ms - clock_offset_ms) * slew_alpha

func _recompute_interp_delay() -> void:
	var combined_jitter := maxf(jitter_ms, _packet_jitter_ms)
	# Need >= 2 snapshot intervals so we always bracket render_time, plus jitter margin
	var desired := snapshot_interval_ms * 2.5 + combined_jitter * 2.5
	var clamped := clampf(desired, MIN_INTERP_DELAY_MS, MAX_INTERP_DELAY_MS)
	# Widen quickly on spikes; shrink gradually when stable to keep latency minimal
	var rate := 0.35 if clamped > interp_delay_ms else 0.08
	interp_delay_ms += (clamped - interp_delay_ms) * rate

func get_server_time_ms(now_ms: int = -1) -> float:
	if now_ms < 0:
		now_ms = Time.get_ticks_msec()
	return float(now_ms) + clock_offset_ms

func get_render_time_ms(now_ms: int = -1) -> float:
	return get_server_time_ms(now_ms) - interp_delay_ms
