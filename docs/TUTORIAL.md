# Mito, a first reading

This is a first reading of Mito for someone who knows mathematics and has not
written programs. Every Mito code block is a whole program, followed by
what it prints. `test/tutorial_test.c3` runs each program and compares its
output with the text below it.

Build Mito with `scripts/capped.sh c3c build -O3`. To run an example, put it
in a file such as `first.mito` and use
`scripts/capped.sh ./build/mito first.mito`.

## 1. A program and its value

A program is a list of definitions. One of them is called `main`, and running
the program computes `main()` and prints the result.

```mito
main(): 2 + 3 * 4 end
```

```text
14
```

`main():` begins the definition and `end` closes it. Between them is the
expression whose value is wanted. The signs `+`, `-` and `*` mean what they
mean on paper, and `*` is done before `+`. Parentheses group as usual.

Several values can be written together, separated by commas, in
parentheses. Division of whole numbers keeps the whole part, and `mod` gives
the remainder:

```mito
main(): (17 / 5, 17 mod 5, (2 + 3) * 4, -7 + 2) end
```

```text
(3, 2, 20, -5)
```

## 2. Functions defined by cases

A function is defined much as in mathematics: its name, its arguments in
parentheses, a colon, and what it gives.

```mito
square(x): x * x end
main(): square(7) end
```

```text
49
```

A function can be defined by cases, one definition for each. The factorial
is 1 at 0, and n times the factorial of n - 1 otherwise:

```mito
factorial(0): 1 end
factorial(n): n * factorial(n - 1) end
main(): factorial(10) end
```

```text
3628800
```

The cases are tried in the order they are written: for `factorial(0)` the
first one fits and gives 1; for any other number the first one does not fit
and the second one is used.

## 3. Names for values

Inside a definition, `name := value` gives a name to a value for the lines
that follow. The last line is the result.

```mito
main():
  a := 3
  b := a * a
  a + b
end
```

```text
12
```

A name stands for one value and keeps it: there is no changing it later.

## 4. Choosing by cases inside a definition

`match` looks at a value and takes the first case that fits it. `< 13`
fits a value less than 13, `_` fits anything.

```mito
classify(age):
  match age:
    < 13: "child"
    < 20: "teen"
    _: "adult"
  end
end
main(): (classify(9), classify(15), classify(40)) end
```

```text
("child", "teen", "adult")
```

A case can be a number, a comparison (`< 5`, `= 0`, `>= 10`), a range
(`in 1 to 9`), several cases joined by `or`, or `_`:

```mito
size(n):
  match n:
    0: "none"
    1 or 2: "a few"
    in 3 to 9: "several"
    _: "many"
  end
end
main(): (size(0), size(2), size(5), size(70)) end
```

```text
("none", "a few", "several", "many")
```

Without a value after `match`, each case is a condition, and the first one
that holds is taken:

```mito
sign(x):
  match:
    x < 0: -1
    x = 0: 0
    _: 1
  end
end
main(): (sign(-4), sign(0), sign(9)) end
```

```text
(-1, 0, 1)
```

For short cases, put the conditions and values in parentheses. Each `or`
after a value introduces another condition or the final fallback.

```mito
sign(x): (x < 0 : -1 or x = 0 : 0 or 1) end
main(): (sign(-4), sign(0), sign(9)) end
```

```text
(-1, 0, 1)
```

The fallback `1` is required. Only the chosen value is evaluated. A
condition can use boolean `or`, as in `(x = 0 or x = 1 : "small" or "other")`.
Parenthesize a branch value that uses boolean `or`.

A definition can carry a condition of its own after `when`; when it does not
hold, the next definition is tried:

```mito
step(n) when n mod 2 = 0: n / 2 end
step(n): 3 * n + 1 end
main(): (step(6), step(7)) end
```

```text
(3, 22)
```

## 5. True and false

Comparisons give `True` or `False`. They combine with `and`, `or` and `not`;
`and` and `or` look at their right side only when the left side does not
already decide.

```mito
between(x, low, high): low <= x and x <= high end
main(): (between(5, 1, 9), between(0, 1, 9), not between(0, 1, 9)) end
```

```text
(True, False, True)
```

## 6. Whole numbers and decimal numbers

There are two kinds of numbers: whole numbers (`I64`) and decimal numbers
(`F64`). A decimal number is written with a point or with an exponent, as in
`2.5` or `1.5e3` (1.5 times 10 to the 3).

```mito
main(): (7 / 2, 7.0 / 2.0, 1.5e3, 0.1 + 0.2) end
```

```text
(3, 3.5, 1500.0, 0.30000000000000004)
```

The last value shows that decimal numbers are kept in binary, so 0.1 and
0.2 are not exact. Mito never turns one kind of number into the other by
itself: `1 + 2.0` has no value.

A definition can ask for a kind of value with `of`. `Number` takes both
kinds. When several definitions fit, the one for the narrower kind is used:

```mito
kind(n of I64): "a whole number" end
kind(x of Number): "some other number" end
kind(_): "not a number" end
main(): (kind(3), kind(2.5), kind("3")) end
```

```text
("a whole number", "some other number", "not a number")
```

## 7. Text

Text is written in double quotes. `text(...)` joins texts and numbers into
one text. When the whole result of a program is a text, it is printed
without its quotes:

```mito
greet(name): text("Hello, ", name, "! You are ", 7 * 6, ".") end
main(): greet("Ada") end
```

```text
Hello, Ada! You are 42.
```

`length` counts the letters of a text, and `=` and `<` compare texts in the
order of a dictionary:

```mito
main(): (length("Mito"), "apple" < "banana", "a" = "a") end
```

```text
(4, True, True)
```

## 8. Several values as one: tuples

Values in parentheses, separated by commas, form one value, a tuple. A tuple
can be taken apart by giving names to its parts:

```mito
divide(a, b): (a / b, a mod b) end
main():
  (quotient, remainder) := divide(17, 5)
  quotient * 5 + remainder
end
```

```text
17
```

`match` can look at several values at once; each case is then a tuple of
cases:

```mito
both(a, b):
  match (a, b):
    (0, 0): "both zero"
    (0, _) or (_, 0): "one zero"
    _: "no zero"
  end
end
main(): (both(0, 0), both(3, 0), both(2, 5)) end
```

```text
("both zero", "one zero", "no zero")
```

## 9. Arrays

An array is a row of values, written in `Array(...)` and separated by spaces.
`length` counts them and `at` picks one by its place, counting from 0:

```mito
main():
  primes := Array(2 3 5 7 11)
  (length(primes), at(primes, 0), at(primes, 4), sum(primes))
end
```

```text
(5, 2, 11, 28)
```

An element with a sign in it is put in parentheses: `Array((1 + 2) 4)`. A
printed array names the kind of its elements: `Array(I64, 2 3 5)`.

`with(array, place, value)` gives the array with one element changed. The
array it was given stays as it was, so a name that holds it still sees the
old element:

```mito
main():
  primes := Array(2 3 5 7 11)
  changed := with(primes, 0, 1)
  (at(changed, 0), at(primes, 0))
end
```

```text
(1, 2)
```

When nothing else uses the array, the change is made where the array is, so
a loop that fills an array costs one step per element:

```mito
squares(items, place):
  match place < length(items):
    True: squares(with(items, place, place * place), place + 1)
    False: items
  end
end
main(): squares(Array(0 0 0 0 0), 0) end
```

```text
Array(I64, 0 1 4 9 16)
```

## 10. Kinds of values of your own

`type` makes a new kind of value with named parts. The value is built by
writing the type's name with its parts, and a definition can take the parts
apart in its argument:

```mito
type Point: x y end
distance2(Point(x1, y1), Point(x2, y2)):
  (x2 - x1) * (x2 - x1) + (y2 - y1) * (y2 - y1)
end
main(): (distance2(Point(0, 0), Point(3, 4)), Point(y := 2, x := 1)) end
```

```text
(25, Point(1, 2))
```

`enum` makes a kind of value with several forms, each with its own parts. A
function defined by cases takes each form in turn:

```mito
enum Shape: Circle(radius) Rectangle(width, height) end
area(Circle(r)): 3 * r * r end
area(Rectangle(w, h)): w * h end
main(): Array(area(Circle(2)) area(Rectangle(3, 5))) end
```

```text
Array(I64, 12 15)
```

## 11. Families of kinds

`abstract` names a family of kinds, and `is` puts a kind in a family. A
definition for the family serves every member; one for a member is used
for that member, as the narrower one.

```mito
abstract Animal
type Dog is Animal: name end
type Cat is Animal: name end
sound(a of Animal): "a sound" end
sound(d of Dog): "woof" end
main(): (sound(Dog("Rex")), sound(Cat("Tom"))) end
```

```text
("woof", "a sound")
```

A kind can leave the kind of a part open, written as a capital letter after
`of`: `type Box of T` holds a `value of T`. A box of a whole number is then a
`Box of I64`, and a definition can ask for exactly that. A `Box of I64` is
also a `Box of Number`, and a definition for `Box` takes every box:

```mito
type Box of T: value of T end
describe(b of Box of I64): "a box of a whole number" end
describe(b of Box of Number): "a box of a number" end
describe(b of Box): "some other box" end
main(): (describe(Box(7)), describe(Box(7.5)), describe(Box("seven"))) end
```

```text
("a box of a whole number", "a box of a number", "some other box")
```

`Option` and `List`, which every program has, leave their part open too, so a
definition can ask for an `Option of I64` or a `List of Text`. `None` and
`Empty` hold no part, so they are a plain `Option` and a plain `List`.

## 12. Functions as values

`do(x): ... end` is a function without a name, a value like any other. It
can be given to another function:

```mito
twice(f, x): f(f(x)) end
main(): twice(do(n): n * 3 end, 2) end
```

```text
18
```

Every program can use a few functions written in Mito itself, the prelude.
`fold` goes through the elements in order and carries a value along; `count`
counts the elements for which a function gives `True`:

```mito
main():
  numbers := Array(4 8 15 16 23 42)
  even := do(n): n mod 2 = 0 end
  (sum(numbers), count(numbers, even), fold(numbers, 0, do(best, n): max(best, n) end))
end
```

```text
(108, 4, 42)
```

A list is a value that can grow: `Link(first, rest)` or `Empty`. `toList`
makes a list of an array, and `map` and `filter` make new lists:

```mito
main():
  numbers := toList(Array(1 2 3 4))
  (map(numbers, do(n): n * n end), filter(numbers, do(n): n > 2 end))
end
```

```text
(Link(1, Link(4, Link(9, Link(16, Empty)))), Link(3, Link(4, Empty)))
```

## 13. Asking for a value: effects

A function can leave a value open, to be supplied by whoever runs it. The
question is declared with `effect`, asked with `Name.question()`, and
answered by `handle`, which runs an expression and answers each question
with `resume(answer)`: the computation goes on with that answer in place of
the question.

```mito
effect Ask: number() end
compute(): Ask.number() + Ask.number() * 10 end
main():
  handle compute():
    Ask.number(): resume(4)
  end
end
```

```text
44
```

A handler can keep a value of its own from one answer to the next, written
`with name := first value`; `resumeWithState(answer, next value)` answers and
sets it for the next question:

```mito
effect Ask: number() end
compute(): Ask.number() * 100 + Ask.number() * 10 + Ask.number() end
main():
  handle compute() with next := 1:
    Ask.number(): resumeWithState(next, next + 1)
  end
end
```

```text
123
```

A handler need not answer. Then the rest of the computation is dropped and
the handler's own value is the result, which is how failures are written:

```mito
effect Failure: fail(reason) end
divide(a, 0): Failure.fail("division by zero") end
divide(a, b): a / b end
main():
  handle (divide(10, 2), divide(1, 0)):
    Failure.fail(reason): text("failed: ", reason)
  end
end
```

```text
failed: division by zero
```

## 14. Every possibility: spread and gather

`spread(a, b, ...)` stands for several values at once, and `gather` collects
the result for every choice, the first choices first:

```mito
main():
  gather:
    a := spread(1, 2, 3)
    b := spread(10, 20)
    a + b
  end
end
```

```text
Link(11, Link(21, Link(12, Link(22, Link(13, Link(23, Empty))))))
```

A choice that does not lead anywhere can give `None`, and the others
`Some(value)`; here are the right triangles with whole sides up to 12:

```mito
choose(low, high):
  match low = high:
    True: low
    _: spread(low, choose(low + 1, high))
  end
end
triangle():
  a := choose(1, 12)
  b := choose(a, 12)
  c := choose(b, 12)
  match a * a + b * b = c * c:
    True: Some((a, b, c))
    _: None
  end
end
main(): filter(gather: triangle() end, do(found): found matches Some(_) end) end
```

```text
Link(Some((3, 4, 5)), Link(Some((6, 8, 10)), Empty))
```

## 15. Writing, reading and files

A program can also talk with whoever runs it. `Console.print(value)` writes
a value on a line of its own, and `Console.readLine()` reads the next line
of what is typed, or given, to the program. They are effects like those of
chapter 13, declared for every program, and when the program does not handle
them, the one who runs it does: the lines appear as they are written, and
the value of `main()` comes last.

```mito
main():
  Console.print("Hello.")
  _ := Console.print(text("Two and two make ", 2 + 2, "."))
  "done"
end
```

```text
Hello.
Two and two make 4.
done
```

An expression on its own before the final result is a statement. It runs
before the next line, and its answer is discarded. `_ :=` spells out the
same discard.

A piecewise condition can also perform an effect. Here `isReady()` prints
while the condition is checked. Its answer is `True`, so the program gives
`"ready"` and skips the fallback.

```mito
isReady():
  Console.print("checking")
  True
end

main(): (isReady() : "ready" or Console.print("waiting")) end
```

```text
checking
ready
```

Things are written in the order the program writes them, even though the
machine may work on several parts of a program at once: the parts of a tuple
from left to right, the arguments of a call, the elements of an array.
`print` gives back the text it wrote, so it can stand inside a value:

```mito
say(word):
  written := Console.print(word)
  length(word)
end
main(): (say("one"), say("three"), say("eleven")) end
```

```text
one
three
eleven
(3, 5, 6)
```

`Console.readLine()` gives `Some(line)`, or `None` when there is nothing more
to read. The examples here are run with nothing to read:

```mito
greet():
  name := match Console.readLine():
    Some(line): line
    None: "whoever you are"
  end
  written := Console.print(text("Hello, ", name, "."))
  name
end
main(): greet() end
```

```text
Hello, whoever you are.
whoever you are
```

In a file `greet.mito`, `printf 'Ada\n' | scripts/capped.sh ./build/mito greet.mito`
gives it a line to read. A handler can answer the questions itself, and then nothing
reaches the outside for them; here it answers the reading, and keeps what is
written instead of letting it out, which is how a test looks at what a
program writes:

```mito
greet():
  name := match Console.readLine():
    Some(line): line
    None: "whoever you are"
  end
  written := Console.print(text("Hello, ", name, "."))
  name
end
main():
  handle greet() with kept := "":
    Console.readLine(): resume(Some("Ada"))
    Console.print(line): resumeWithState(line, text(kept, line))
    return(name): (name, kept)
  end
end
```

```text
("Ada", "Hello, Ada.")
```

`Files.write(path, value)` puts a value in a file, and `Files.read(path)`
gives what a file holds, as a text:

```mito
main():
  written := Files.write("build/tutorial-greeting.txt", "Hello from a file.")
  Files.read("build/tutorial-greeting.txt")
end
```

```text
Hello from a file.
```

A file may not be there, or may not be readable. Then the program performs
`FileError.cannotRead(path, reason)` where it asked for the file (and
`FileError.cannotWrite(path, reason)` for writing), which a handler takes like
any other question:

```mito
main():
  handle Files.read("notes.txt"):
    FileError.cannotRead(path, reason): text(path, " cannot be read: ", reason)
  end
end
```

```text
notes.txt cannot be read: no such file
```

Without a handler, `main(): Files.read("notes.txt") end` stops there and says
so: `line 1, column 9: the file "notes.txt" cannot be read (no such file):
FileError.cannotRead was performed, and no handler takes it`.

## 16. Kinds with several parameters, and maps

A kind of value can take several types as parameters. A pair of two things
of any types is written once:

```mito
type Pair of (A, B): first of A second of B end

describe(p of Pair of (I64, Text)): "a number and a name" end
describe(p of Pair of (Number, B)): "a number and something" end
describe(p of Pair of (A, B)): "some pair" end

main(): (describe(Pair(1, "one")), describe(Pair(2.5, True)), describe(Pair("a", "b"))) end
```

```text
("a number and a name", "a number and something", "some pair")
```

`Pair of (I64, Text)` is a pair whose first part is an I64 and whose second
is a text; it is also a `Pair of (Number, B)`, since an I64 is a Number and
`B`, a letter that names no type, stands for any type. The most specific
method runs.

A letter written twice in one method's head means the same type at both
places:

```mito
same(a of T, b of T): "the same type" end
same(a, b): "different types" end

main(): (same(1, 2), same(1, "two")) end
```

```text
("the same type", "different types")
```

A map gives a value for each of its keys. `Map("ann" 31, "bob" 27)` makes
one; `insert` gives a map with one more key, `remove` one with one less,
`find` gives `Some(value)` or `None`, and `keys`, `values`, `size` and `fold`
look at all of it, in the order of the keys:

```mito
main():
  ages := insert(Map("ann" 31, "bob" 27), "cid", 40)
  (find(ages, "bob"), find(ages, "dan"), size(remove(ages, "ann")), keys(ages),
    fold(ages, 0, do(total, name, age): total + age end))
end
```

```text
(Some(27), None, 2, Link("ann", Link("bob", Link("cid", Empty))), 98)
```

A map is a balanced tree of the keys, compared with `<` and `=`, so finding
or inserting one key among a million takes about twenty steps down the tree.

The condition of a piecewise expression can use `matches` to name a value.
In this example, `n` names the quantity inside `Some(n)` and supplies the
result of that branch. When the key is missing, the result is `0`.

```mito
quantity(stock, sku): (find(stock, sku) matches Some(n) : n or 0) end

main():
  stock := Map("pens" 4)
  (quantity(stock, "pens"), quantity(stock, "paper"))
end
```

```text
(4, 0)
```

## 17. Ranges, fields, and typed functions

`2 to 5` describes the numbers from 2 through 5, including both ends. A
`Range` value has fields `low` and `high`. The dot in `numbers.low` reads a
field, and the dot in `numbers.count(even)` calls `count(numbers, even)`.

```mito
main():
  numbers := 2 to 5
  even := do(n of I64) of Bool: n mod 2 = 0 end
  (numbers.low, numbers.high, numbers.sum(), numbers.count(even))
end
```

```text
(2, 5, 14, 2)
```

`of I64` on `n` checks the argument and `of Bool` after the parentheses
checks the answer. A failed check performs `TypeError.typeError(value)`.

To pass a value through several operations, use `chain`. The first chain
below builds an `Inventory` using `stock` as its constructor argument.
The second reads the `.stock` field, looks up `"pens"`, and feeds that
answer to `valueOr`.

```mito
type Inventory: stock end

main():
  stock := Map("pens" 4)
  inventory := chain stock: Inventory end
  chain inventory: .stock, find("pens"), valueOr(0) end
end
```

```text
4
```

Commas separate steps on one line. For longer chains, put each step on a
line of its own. A call such as `find("pens")` receives the incoming value
as its first argument. An argument containing `_` instead uses the incoming
value where `_` appears.

Ranges also work with `forEach`, `fold`, `any`, `all`, and `toList`. Once you
have a list, `take` keeps a prefix and `drop` skips one. `reverse` gives the
elements in reverse order, `zip` makes pairs until either list ends, and
`flatMap` joins the lists returned by a function applied to each element.
`isEmpty` and `size` work on lists, arrays, and maps.

## 18. Array patterns and extra arguments

In a pattern, `Array(a, b)` takes an array of exactly two elements and
names them `a` and `b`. `Array()` matches an empty array.

```mito
describe(Array()): "empty" end
describe(Array(a, b)): text("total ", a + b) end
describe(_): "another length" end

main(): (describe(Array(I64)), describe(Array(3 4)), describe(Array(1))) end
```

```text
("empty", "total 7", "another length")
```

Write `rest...` at the end of a parameter list to collect any extra arguments
into an array. A fixed-arity definition takes precedence at its own arity.

```mito
total(first, rest...): first + rest.sum() end

main(): (total(10), total(10, 2, 3)) end
```

```text
(10, 15)
```

## 19. Types as values

`typeOf(42)` gives `I64` as a value, of type `Type of I64`. You can compare
it with a type name using `=` or give it to a function. Here the type value
chooses the method that supplies a zero of that type.

```mito
zero(t of Type of I64): 0 end
zero(t of Type of F64): 0.0 end

main(): (typeOf(42), typeOf(42) = I64, zero(typeOf(3.5))) end
```

```text
(I64, True, 0.0)
```

## 20. Mutable cells

A cell is a place to keep a value that can change during a run. You keep
its handle, which `Cells.create` gives you, and use that same handle to
read or replace the value. The runtime performs these requests in order.

```mito
main():
  score := Cells.create(10)
  before := Cells.read(score)
  written := Cells.write(score, before + 5)
  (before, written, Cells.read(score))
end
```

```text
(10, 15, 15)
```

`Cells.write` gives the value it wrote. A bad handle performs
`CellError.invalidCell`, and a program can handle a cell operation the
same way it handles a console operation.

Each step of a chain can perform an effect. In this example, `_ + 5`
adds `5` to the incoming value of `10` and uses the result as the second
argument to `Cells.write`. `Console.print` sees the answer of the write.

```mito
main():
  score := Cells.create(10)
  before := Cells.read(score)
  chain before:
    Cells.write(score, _ + 5)
    Console.print
  end
  (before, Cells.read(score))
end
```

```text
15
(10, 15)
```

## 21. Calling and mocking foreign functions

A foreign function is implemented outside Mito. This example calls the C
math library (`"m"`) and standard C library (`"c"`). The types in the
declarations tell Mito how to pass an argument and read the answer. For
example, `CString` passes a text as a C string and `CSize` reads a C `size_t`.

```mito
foreign pure library "m" as Math: sqrt(x of F64) of F64 end

foreign library "c" as Sys: strlen(value of CString) of CSize end

main():
  realLength := Sys.strlen("mito")
  mockLength := handle Sys.strlen("mito"):
    Sys.strlen(_): resume(100)
  end
  (Math.sqrt(81.0), realLength, mockLength)
end
```

```text
(9.0, 4, 100)
```

The three-line handler answers the second length request with `100`, so
the C function is called only for `realLength`. A mock is a replacement
like this, useful when a test needs a predictable answer. Errors from the
runtime, such as a missing C symbol, perform `ForeignError.failed` with the
operation name and reason.

`foreign host` declares a function supplied by an application that embeds
Mito. A handler can supply an answer during a test without that application.
Here it returns the name it receives, prefixed with `"Hello, "`.

```mito
foreign host Greeter: greet(name of Text) of Text end

main():
  handle Greeter.greet("Mito"):
    Greeter.greet(name): resume(text("Hello, ", name))
  end
end
```

```text
Hello, Mito
```

The application registers a real callback with `mito_register_host` from
`include/mito.h`. When a C function returns a resource such as a pointer
from `malloc`, a declaration such as `handle Buffer closed by free` gives
Mito a handle for it. Mito checks the handle's generation so that an old
handle cannot refer to a different resource later. The runtime calls `free`
on buffers still open at the end of the run. [C embedding header](../include/mito.h) · [Foreign function reference](LANGUAGE.md#foreign-functions)

## 22. Checking, building, and working interactively

`--help` lists the commands and `--version` prints the installed version.
Use `check` to find source errors and `format --check` to test the layout
without changing the file. `--stats` adds reduction counts and timing on
stderr when you run a program.

```sh
scripts/capped.sh ./build/mito check first.mito
scripts/capped.sh ./build/mito format first.mito --check
scripts/capped.sh ./build/mito first.mito --stats
```

`mito build --executable` packages the program with its runtime. Run that
file directly. For a program with foreign calls, `--no-ffi` turns an
unhandled native request into `ForeignError.failed`. Mock handlers still
work because they answer the request inside the program.

```sh
scripts/capped.sh ./build/mito build first.mito --executable -o build/first
scripts/capped.sh ./build/first --no-ffi
```

`mito bindgen` can write the first draft of a binding from a C header. The
following creates a declaration for `sqrt`. Check the generated declaration
against the C signature before using it.

```sh
printf 'double sqrt(double x);\n' > build/demo_math.h
scripts/capped.sh ./build/mito bindgen build/demo_math.h --library m --as Math -o build/demo_math.mito
```

Start the interactive session with `scripts/capped.sh ./build/mito --repl`.
It keeps definitions as you enter them. `:reset` discards those definitions,
and `:limit 100000` sets the number of reduction steps allowed for an
expression. Enter `:limit` on its own to see the current limit.
