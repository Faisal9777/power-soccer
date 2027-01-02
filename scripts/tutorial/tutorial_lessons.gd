extends RefCounted
## All tutorial content lives here. New lesson = new entry in LESSONS.
##
## Lesson keys: id (unique, used to save progress), title, about, steps,
##              real_stamina (true = don't top stamina up during practice)
## Step keys:
##   text        instruction; {action_name} becomes the player's key binding
##   mobile      touch wording (optional, falls back to text)
##   check       runs _check_<name>() in tutorial_director.gd
##   amount      number that check needs (seconds, metres, stamina...)
##   player      "start" | "penalty"   where to put the player
##   ball        "center" | "front" | "penalty" | "roll"
##   spawn       "teammate" | "opponent"
##   point_at    "ball" | "ring" | "enemy_goal" | "own_goal" | "dummy"
##   action      touch button to pulse on mobile
##   keep_latch  true = the ball stays latched from the previous step

const SAVE_PATH := "user://tutorial.cfg"

const LESSONS: Array[Dictionary] = [
	{
		"id": "basics",
		"title": "1. The basics",
		"about": "Look around, move, find the ball and both goals, then score.",
		"steps": [
			{"check": "look", "amount": 4.0, "player": "start",
				"text": "Move the mouse to look around.",
				"mobile": "Drag an empty part of the screen to look around."},
			{"check": "reach", "player": "start", "point_at": "ring",
				"text": "Walk into the yellow ring with {move_forward} {move_left} {move_back} {move_right}.",
				"mobile": "Push the stick to walk into the yellow ring."},
			{"check": "near_ball", "ball": "center", "point_at": "ball",
				"text": "This is the ball. The markers on screen point to the ball and both goals. Walk up to the ball."},
			{"check": "look_at", "player": "start", "point_at": "enemy_goal",
				"text": "You're on the blue team, so you score in the red goal. Look at it."},
			{"check": "look_at", "point_at": "own_goal",
				"text": "This is your blue goal. Keep the ball out of it. Turn around and look."},
			{"check": "goal", "player": "penalty", "ball": "penalty", "point_at": "enemy_goal",
				"action": "shoot_touch",
				"text": "Score! Face the red goal, walk up to the ball, then hold and release {shoot}.",
				"mobile": "Score! Face the red goal, walk up to the ball, then hold and release Shoot."},
		],
	},
	{
		"id": "stamina",
		"title": "2. Sprint, stamina and jumping",
		"about": "Go faster, manage your stamina bar and steer in the air.",
		"real_stamina": true,
		"steps": [
			{"check": "sprint", "amount": 1.5, "player": "start",
				"text": "Hold {sprint} while moving to sprint.",
				"mobile": "Push the stick past its outer ring to sprint."},
			{"check": "stamina_low", "amount": 50.0,
				"text": "Sprinting uses stamina (the bar, bottom right). Keep sprinting until it's below half."},
			{"check": "stamina_high", "amount": 90.0,
				"text": "Stop sprinting. Stamina refills while you're on the ground."},
			{"check": "jump", "action": "jump",
				"text": "Press {jump} to jump. Jumping costs stamina too.",
				"mobile": "Tap Jump. Jumping costs stamina too."},
			{"check": "air_move", "amount": 0.35, "action": "jump",
				"text": "Jump again and steer while airborne. You have less control up there.",
				"mobile": "Jump again and push the stick while airborne. You have less control up there."},
		],
	},
	{
		"id": "shooting",
		"title": "3. Shooting and aiming",
		"about": "Charge power, choose a direction and use the aim arrow.",
		"steps": [
			{"check": "ball_in_range", "player": "start", "ball": "front", "point_at": "ball",
				"text": "Walk up to the ball. When you can kick it, the aim arrow appears."},
			{"check": "kick", "ball": "front", "action": "shoot_touch",
				"text": "Tap {shoot} for a soft touch.",
				"mobile": "Tap Shoot for a soft touch."},
			{"check": "power_kick", "amount": 0.8, "ball": "front", "action": "shoot_touch",
				"text": "Hold {shoot} until the charge bar is nearly full, then release.",
				"mobile": "Hold Shoot until the charge bar is nearly full, then release."},
			{"check": "side_kick", "ball": "front", "action": "shoot_touch",
				"text": "The ball goes the way you're moving. Hold {move_left} or {move_right} as you release a shot.",
				"mobile": "The ball goes the way you're moving. Push the stick sideways as you release a shot."},
			{"check": "aim_kick", "ball": "front",
				"text": "Hold the right mouse button, move the mouse to pick where you hit the ball, then shoot. Hit low to lift it; hit one side to send it the other way.",
				"mobile": "Drag the aim stick to pick where you hit the ball, then shoot. Hit low to lift it; hit one side to send it the other way."},
			{"check": "goal", "player": "penalty", "ball": "penalty", "point_at": "enemy_goal",
				"action": "shoot_touch",
				"text": "Put it together: score in the red goal."},
		],
	},
	{
		"id": "control",
		"title": "4. Ball control",
		"about": "Stop the ball, dribble, flick it up and latch it to you.",
		"steps": [
			{"check": "stop_ball", "player": "start", "ball": "roll", "point_at": "ball",
				"action": "stop_ball",
				"text": "The ball is rolling to you. Press {stop_ball} when it's close to stop it.",
				"mobile": "The ball is rolling to you. Tap Stop when it's close."},
			{"check": "side_dribble", "ball": "front", "action": "dribble",
				"text": "Get close behind the ball. Hold {dribble} with {move_left} or {move_right} to nudge it sideways.",
				"mobile": "Get close behind the ball. Hold Dribble and push the stick left or right."},
			{"check": "flick", "ball": "front", "action": "dribble",
				"text": "Hold {dribble} with {move_forward} to flick the ball up.",
				"mobile": "Hold Dribble and push the stick forward to flick the ball up."},
			{"check": "latch", "ball": "front", "action": "ball_latch",
				"text": "Get close and press {ball_latch} to latch the ball to you.",
				"mobile": "Get close and tap Latch to stick the ball to you."},
			{"check": "carry", "amount": 4.0, "keep_latch": true,
				"text": "Carry the ball. Latching drains stamina and slows you a lot on the ground, but not in the air."},
			{"check": "unlatch", "keep_latch": true, "action": "ball_latch",
				"text": "Press {ball_latch} again to let go. Shooting also releases it.",
				"mobile": "Tap Latch again to let go. Shooting also releases it."},
		],
	},
	{
		"id": "teamwork",
		"title": "5. Passing and tackling",
		"about": "Pass to a teammate automatically and win the ball back.",
		"steps": [
			{"check": "pass", "player": "start", "spawn": "teammate", "ball": "front",
				"point_at": "dummy", "action": "assist_pass",
				"text": "That's your teammate. With the ball close, press {assist_pass} to pass to them. In a match this recharges for 20 seconds.",
				"mobile": "That's your teammate. With the ball close, tap Pass. In a match this recharges for 20 seconds."},
			{"check": "tackle", "player": "start", "action": "tackle",
				"text": "Run, then press {tackle} to slide tackle. In a match this recharges for 20 seconds.",
				"mobile": "Run, then tap Tackle to slide. In a match this recharges for 20 seconds."},
			{"check": "steal", "player": "start", "spawn": "opponent", "point_at": "dummy",
				"action": "tackle",
				"text": "The opponent is holding the ball. Run at them and press {tackle} to take it.",
				"mobile": "The opponent is holding the ball. Run at them and tap Tackle to take it."},
		],
	},
]


static func is_done(id: String) -> bool:
	var cfg := ConfigFile.new()
	cfg.load(SAVE_PATH)
	return cfg.get_value("done", id, false)


static func set_done(id: String) -> void:
	var cfg := ConfigFile.new()
	cfg.load(SAVE_PATH)
	cfg.set_value("done", id, true)
	cfg.save(SAVE_PATH)


static func panel_style(color := Color(0.11, 0.13, 0.28)) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(10)
	box.set_content_margin_all(14)
	return box
