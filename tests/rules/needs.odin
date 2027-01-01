// Cases for the rule `needs`.
package cases

import "core:c"
import "core:fmt"
import "core:log"
import "core:math"
import "core:math/rand"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sync/chan"
import "core:thread"
import "core:time"

World :: struct {
	at, speed: f32,
	on_hit:    proc(world: ^World),
	names:     map[int]string,
	log:       [dynamic]string,
}

counter: int
limit :: 4
@(rodata)
table := [3]f32{1, 2, 3}

foreign import libc "system:c"
foreign libc {
	abs :: proc(x: c.int) -> c.int ---
}

// ---- used directly ----

// needs: nothing
opens :: proc(path: string) -> bool {
	return os.exists(path) // want
}

// needs: files
reads_clock :: proc(path: string) -> (bool, time.Time) {
	return os.exists(path), time.now() // want
}

// needs: nothing
prints :: proc(x: int) {
	fmt.println(x) // want
}

// needs: nothing
logs :: proc(x: int) {
	log.info(x) // want
}

// needs: nothing
rolls :: proc() -> f32 {
	return rand.float32() // want
}

// needs: nothing
counts :: proc() {
	counter += 1 // want
}

// needs: nothing
keeps_count :: proc() -> int {
	@(static) calls: int
	calls += 1 // want
	return calls
}

// needs: nothing
allocates :: proc() -> []int {
	return make([]int, 3) // want
}

// needs: nothing
grows :: proc(world: ^World) {
	append(&world.log, "hit") // want
}

// needs: nothing
adds_key :: proc(world: ^World) {
	world.names[3] = "zombie" // want
}

// needs: nothing
names_the_heap :: proc() -> string {
	return strings.clone("x", context.allocator) // want
}

// needs: nothing
calls_field :: proc(world: ^World) {
	world.on_hit(world) // want
}

// needs: nothing
calls_variable :: proc(world: ^World) {
	hit := world.on_hit
	hit(world) // want
}

// needs: nothing
calls_c :: proc() -> c.int {
	return abs(-2) // want
}

// needs: nothing
locks :: proc(m: ^sync.Mutex) {
	sync.lock(m) // want
	sync.unlock(m)
}

// needs: files
exits :: proc() {
	os.exit(1) // want
}

// ---- used further down ----

save :: proc(path: string) {
	write_text(path, "x")
}

write_text :: proc(path, text: string) {
	_ = os.write_entire_file(path, transmute([]u8)text)
}

// needs: nothing
two_calls_down :: proc() {
	save("a") // want
}

pings :: proc(n: int) {
	if n > 0 {
		pongs(n - 1)
	}
}

pongs :: proc(n: int) {
	time.sleep(1)
	pings(n)
}

// needs: nothing
into_a_loop_of_calls :: proc() {
	pings(3) // want
}

// needs: clock
@(require_results)
stamp :: proc() -> time.Time {
	return time.now()
}

// needs: nothing
calls_a_marked_one :: proc() -> time.Time {
	return stamp() // want
}

first :: proc(items: []$T) -> T {
	fmt.println(len(items))
	return items[0]
}

// needs: nothing
through_a_generic :: proc() -> int {
	return first([]int{1, 2}) // want
}

each :: proc(n: int, body: proc(i: int)) {
	for i in 0 ..< n {
		body(i)
	}
}

// needs: nothing
hands_over_a_printer :: proc() {
	each(3, print_one) // want
}

print_one :: proc(i: int) {
	fmt.println(i)
}

// needs: nothing
hands_over_a_literal :: proc() {
	each(3, proc(i: int) {
		fmt.println(i) // want
	})
}

@(deferred_none = leave)
enter :: proc() {}

leave :: proc() {
	fmt.println("left")
}

// needs: nothing
leaves_at_the_end :: proc() {
	enter() // want
}

// ---- comments that say nothing ----

// needs: file // want
misspelled :: proc() {}

// needs: clock // want

lonely := 3

// ---- fine ----

// needs: nothing
ok_moves :: proc(world: ^World, dt: f32) {
	world.at += world.speed * dt * table[1] * limit
	world.at = math.sin(math.clamp(world.at, 0, 10))
	assert(world.at >= 0, "left the world")
}

// needs: files, clock
ok_says_so :: proc(path: string) -> time.Time {
	save(path)
	return stamp()
}

// needs: nothing
ok_given_allocator :: proc(allocator: mem.Allocator) -> string {
	names := make([]string, 2, allocator)
	names[0] = strings.clone("x", allocator = allocator)
	temp := fmt.tprintf("%s", names[0])
	return strings.clone(temp, context.temp_allocator)
}

// needs: nothing
ok_seeded :: proc(generator: rand.Generator) -> f32 {
	return rand.float32(generator)
}

// needs: nothing
ok_calls_parameter :: proc() {
	each(3, proc(i: int) {
		_ = i * 2
	})
}

// needs: nothing
ok_time_as_number :: proc(t: time.Duration) -> f64 {
	return time.duration_seconds(t)
}

// needs: nothing
ok_accepted :: proc(x: int) {
	// lint:ignore needs: only while looking for a bug
	fmt.println(x)
}

ok_not_marked :: proc() {
	fmt.println(counter)
}

// ---- never ----

// never: files
denied :: proc(path: string) -> bool {
	return os.exists(path) // want
}

// never: clock
denied_below :: proc(path: string) -> bool {
	fmt.println(path)
	return middle() > 0 // want
}

middle :: proc() -> i64 {
	return time.time_to_unix(stamp())
}

// never: clock
ok_denies_other_things :: proc(path: string) -> bool {
	fmt.println(path, counter)
	return os.exists(path)
}

// A comment is taken at its word.
// never: clock
denied_by_word :: proc() -> int {
	return says_clock() // want
}

// needs: clock
says_clock :: proc() -> int {
	return 1
}

// needs: files, console
// never: blocking
both :: proc(path: string) {
	fmt.println(path)
	_ = os.exists(path) // want
}

// never: files
// never: memory
two_lines :: proc(path: string) -> []int {
	_ = os.exists(path) // want
	return make([]int, 2) // want
}

// never: nothing // want
nothing_denied :: proc() {}

// needs: blocking // want
waits_is_no_need :: proc() {}

// ---- waiting ----

lock: sync.Mutex
done: sync.Sema
box: chan.Chan(int)
taken: int

// never: blocking
waits_for_lock :: proc() {
	sync.lock(&lock) // want
	sync.unlock(&lock)
}

// never: blocking
waits_in_guard :: proc() {
	if sync.guard(&lock) { // want
		counter += 1
	}
}

// never: blocking
waits_for_signal :: proc() {
	sync.sema_wait(&done) // want
}

// never: blocking
sleeps :: proc() {
	time.sleep(time.Millisecond) // want
}

// never: blocking
receives :: proc() -> int {
	return chan.recv(box) or_else 0 // want
}

// never: blocking
joins :: proc(t: ^thread.Thread) {
	thread.join(t) // want
}

// never: blocking
dials :: proc() {
	_, _ = net.dial_tcp("localhost:80") // want
}

// A `needs` comment in between says nothing of waiting, so it must still come through.
// never: blocking
waits_below :: proc() {
	says_threads() // want
}

// needs: threads, globals
says_threads :: proc() {
	sync.lock(&lock)
	sync.unlock(&lock)
}

// never: blocking
ok_does_not_wait :: proc() -> (int, bool) {
	if sync.try_lock(&lock) {
		sync.unlock(&lock)
	}
	sync.sema_post(&done)
	sync.atomic_add(&taken, 1)
	_ = time.now()
	fmt.println(net.address_to_string(net.IP4_Loopback))
	return chan.try_recv(box)
}

// never: blocking, files
ok_calls_itself :: proc(n: int) -> int {
	return n == 0 ? 0 : ok_calls_itself(n - 1)
}
