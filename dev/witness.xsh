##! Exact exit checks for the trusted x86 one-page fixture.

## Every byte must be observed on COM1 before the reset request.
export proc check_io(nonce: Str, trace: Str) {
  let serial = bytes.from_text(f"{nonce}\n")
  let events = [f"1016 {serial.byte_at(i) ?? -1}\n" for i in range(serial.len())]
  fail "incorrect port trace" unless trace == events.join("") + "100 254\n"
}

## The executable has to match the independently selected build.
export proc check_binary(file: Path, expected: Str, reference: Str) {
  let actual = hash.sha256(file)?.hex()
  fail "reference substituted as subject" if actual == reference
  fail "unexpected executable" unless actual == expected
}

## Check refusal paths without running an untrusted program.
export proc controls() {
  let nonce = random.secure_bytes(16)?.hex()
  let serial = bytes.from_text(nonce)
  var trace = ""
  for index in range(32) {
    let value = serial.byte_at(index) ?? -1
    trace += f"1016 {value}\n"
  }
  let complete = trace + "1016 10\n100 254\n"
  check_io(nonce, complete)
  assert check_io(nonce, "") is Err(_)
  assert check_io(nonce, trace) is Err(_)
  assert check_io(nonce, complete + "100 254\n") is Err(_)
  assert check_io(nonce, complete.replace("1016 ", with: "1017 ")) is Err(_)
  assert check_io(f"wrong-{nonce}", complete) is Err(_)
  let runtime = applet.current_exe()?
  let reference = process.script_path()?
  let expected = hash.sha256(runtime)?.hex()
  let forbidden = hash.sha256(reference)?.hex()
  check_binary(runtime, expected, forbidden)
  assert check_binary(reference, expected, forbidden) is Err(_)
  assert check_binary(runtime, forbidden, forbidden) is Err(_)
  let hung = try run.capture --text --timeout=100ms sleep 5
  match hung {
    Err(ProcessError.Timeout {..}) => print "witness controls passed"
    else => fail "deadline control did not time out"
  }
}
