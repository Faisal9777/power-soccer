class_name StateResponse
extends RefCounted

enum Code {
	OK,
	REJECTED,
	NOT_FOUND,
	INVALID_STATE,
	UNAUTHORIZED,
	ERROR
}

var code: Code
var message: String
var body: Dictionary

var is_ok: bool:
	get:
		return code == Code.OK

func _init(p_code: Code = Code.OK, p_message: String = "", body : Dictionary = {}) -> void:
	code = p_code
	message = p_message
	body = body


static func success(message: String = "Success", body : Dictionary = {}) -> StateResponse:
	return StateResponse.new(Code.OK, message, body)

static func rejected(message: String = "Request rejected", body : Dictionary = {}) -> StateResponse:
	return StateResponse.new(Code.REJECTED, message, body)


static func error(message: String = "An error occurred") -> StateResponse:
	return StateResponse.new(Code.ERROR, message)
