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

func _init(p_code: Code = Code.OK, p_message: String = "", b : Dictionary = {}) -> void:
	code = p_code
	message = p_message
	body = b


static func success(message: String = "Success", b : Dictionary = {}) -> StateResponse:
	return StateResponse.new(Code.OK, message, b)

static func rejected(message: String = "Request rejected", b : Dictionary = {}) -> StateResponse:
	return StateResponse.new(Code.REJECTED, message, b)


static func error(message: String = "An error occurred") -> StateResponse:
	return StateResponse.new(Code.ERROR, message)
