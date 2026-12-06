module mito;

// The prelude: Mito functions every program sees without an import, unless
// it is run with --no-prelude. A program's method of the same name and number
// of parameters extends the prelude's function; it does not hide it.
// It is translated with the program, as a module of its own.
const String PRELUDE_PATH = "prelude";

const String PRELUDE = `module prelude

export enum Option of T: Some(value of T) None end

# A list made of links, for what arrays cannot do yet: grow. An untyped tail is not reduced.
export enum List of T: Link(head of T, tail) Empty end

# The smaller, the larger and the distance from zero of two numbers of one type.
export min(a of I64, b of I64):
  match:
    b < a: b
    _: a
  end
end

export min(a of F64, b of F64):
  match:
    b < a: b
    _: a
  end
end

export max(a of I64, b of I64):
  match:
    b > a: b
    _: a
  end
end

export max(a of F64, b of F64):
  match:
    b > a: b
    _: a
  end
end

export abs(a of I64):
  match:
    a < 0: -a
    _: a
  end
end

# -0.0 gives 0.0.
export abs(a of F64):
  match:
    a < 0.0: -a
    a = 0.0: 0.0
    _: a
  end
end

export valueOr(Some(value), _): value end
export valueOr(None, otherwise): otherwise end

# f applied to every element in order, for what it performs; gives how many
# elements it took.
export forEach(items of Array, f): forEachFrom(items, f, 0) end
export forEach(items of List, f): forEachLink(items, f, 0) end

forEachFrom(items, f, index):
  match index < length(items):
    False: index
    _:
      done := f(at(items, index))
      forEachFrom(items, f, index + 1)
  end
end

forEachLink(Empty, _, taken): taken end
forEachLink(Link(head, tail), f, taken):
  done := f(head)
  forEachLink(tail, f, taken + 1)
end

# f(accumulator, element) from the first element to the last.
export fold(items of Array, first, f): foldFrom(items, first, f, 0) end
export fold(Empty, accumulator, _): accumulator end
export fold(Link(head, tail), accumulator, f): fold(tail, f(accumulator, head), f) end

foldFrom(items, accumulator, f, index):
  match index < length(items):
    False: accumulator
    _: foldFrom(items, f(accumulator, at(items, index)), f, index + 1)
  end
end

# The sum of numbers of one type, I64 or F64, from the first element on; 0 for none.
export sum(items of Array):
  match length(items):
    0: 0
    _: foldFrom(items, at(items, 0), do(total, element): total + element end, 1)
  end
end
export sum(Empty): 0 end
export sum(Link(head, tail)): fold(tail, head, do(total, element): total + element end) end

export count(items of Array, predicate):
  fold(items, 0, do(counted, element):
    match predicate(element):
      True: counted + 1
      _: counted
    end
  end)
end
export count(items of List, predicate):
  fold(items, 0, do(counted, element):
    match predicate(element):
      True: counted + 1
      _: counted
    end
  end)
end

# Whether predicate holds for an element, or for all; they stop at the first that decides.
export any(items of Array, predicate): anyFrom(items, predicate, 0) end
export any(Empty, _): False end
export any(Link(head, tail), predicate):
  match predicate(head):
    True: True
    _: any(tail, predicate)
  end
end

anyFrom(items, predicate, index):
  match index < length(items):
    False: False
    _:
      match predicate(at(items, index)):
        True: True
        _: anyFrom(items, predicate, index + 1)
      end
  end
end

export all(items of Array, predicate): allFrom(items, predicate, 0) end
export all(Empty, _): True end
export all(Link(head, tail), predicate):
  match predicate(head):
    True: all(tail, predicate)
    _: False
  end
end

allFrom(items, predicate, index):
  match index < length(items):
    False: True
    _:
      match predicate(at(items, index)):
        True: allFrom(items, predicate, index + 1)
        _: False
      end
  end
end

# A list of the elements of an array, a list, or a range, and lists made from lists.
export toList(items of Array): toListFrom(items, length(items), Empty) end
export toList(items of List): items end
export toList(Range(low, high)): rangeToList(low, high) end

toListFrom(items, index, list):
  match index > 0:
    False: list
    _: toListFrom(items, index - 1, Link(at(items, index - 1), list))
  end
end

rangeToList(low, high):
  match low > high:
    True: Empty
    _: Link(low, rangeToList(low + 1, high))
  end
end

export map(Empty, _): Empty end
export map(Link(head, tail), f): Link(f(head), map(tail, f)) end

export filter(Empty, _): Empty end
export filter(Link(head, tail), keep):
  match keep(head):
    True: Link(head, filter(tail, keep))
    _: filter(tail, keep)
  end
end

# The elements of first, then those of second.
export append(Empty, second): second end
export append(Link(head, tail), second): Link(head, append(tail, second)) end

export isEmpty(Empty): True end
export isEmpty(Link(_, _)): False end
export isEmpty(items of Array): length(items) = 0 end
export isEmpty(Leaf): True end
export isEmpty(Node(_, _, _, _, _)): False end

export size(Empty): 0 end
export size(Link(_, tail)): 1 + size(tail) end
export size(items of Array): length(items) end

export reverse(items of List): reverseInto(items, Empty) end

export take(Empty, _): Empty end
export take(Link(head, tail), n):
  match n <= 0:
    True: Empty
    _: Link(head, take(tail, n - 1))
  end
end

export drop(Empty, _): Empty end
export drop(Link(head, tail), n):
  match n <= 0:
    True: Link(head, tail)
    _: drop(tail, n - 1)
  end
end

export zip(first of List, second of List):
  match (first, second):
    (Link(a, restA), Link(b, restB)): Link((a, b), zip(restA, restB))
    _: Empty
  end
end

export flatMap(Empty, _): Empty end
export flatMap(Link(head, tail), f): append(f(head), flatMap(tail, f)) end

# Ranges: low to high, inclusive at both ends.
export type Range: low high end

# Types as values: I64, Point, etc. are values of Type of T; typeOf(v) gives a value's type.
export type Type of T: typeId of I64 end

export forEach(Range(low, high), f): forEachRange(low, high, f, 0) end

forEachRange(current, high, f, taken):
  match current > high:
    True: taken
    _:
      done := f(current)
      forEachRange(current + 1, high, f, taken + 1)
  end
end

export fold(Range(low, high), accumulator, f): foldRange(low, high, accumulator, f) end

foldRange(current, high, accumulator, f):
  match current > high:
    True: accumulator
    _: foldRange(current + 1, high, f(accumulator, current), f)
  end
end

export sum(Range(low, high)): foldRange(low, high, 0, do(total, x): total + x end) end

export count(Range(low, high), predicate):
  foldRange(low, high, 0, do(counted, element):
    match predicate(element):
      True: counted + 1
      _: counted
    end
  end)
end

export any(Range(low, high), predicate): anyRange(low, high, predicate) end

anyRange(current, high, predicate):
  match current > high:
    True: False
    _:
      match predicate(current):
        True: True
        _: anyRange(current + 1, high, predicate)
      end
  end
end

export all(Range(low, high), predicate): allRange(low, high, predicate) end

allRange(current, high, predicate):
  match current > high:
    True: True
    _:
      match predicate(current):
        True: allRange(current + 1, high, predicate)
        _: False
      end
  end
end

# Spreads. spread(a, b, c) in source becomes
# spread(do(): a end, do(): spread(do(): b end, do(): c end) end): each
# alternative is evaluated only when it is chosen. A block gather: ... end
# becomes gather(do(): ... end): it runs the block once for every choice of
# its spreads, the first alternative first, depth first, and gives the List
# of the results in that order.
export effect Spread: choose() end

export spread(first, second):
  match Spread.choose():
    0: first()
    _: second()
  end
end

export gather(block):
  handle block():
    Spread.choose(): append(resume(0), resume(1))
    return(value): Link(value, Empty)
  end
end

# Green threads. threads(main) runs main() and the threads it spawns, one at
# a time: a thread runs until it performs Thread.yield(), then waits at the
# end of the queue while the next one runs. spawn(work) queues a thread that
# runs work() and goes on itself. The handler's state is the queue, a List of
# waiting threads; a waiting thread is a pair of the value to resume it with
# and a function that resumes it under the handler, given that value and the
# queue. Once main() has its result, a waiting thread that gives that result
# goes to the end of the queue until the queue has nothing else. The result
# of threads(main) is that of main(), after every thread has ended.
#
# Written around the machine as it was: a function that resumes takes the
# value with the queue, so that its whole body waits for its argument, and
# the arms do not take the queue apart before they resume. The machine left
# a few cells behind for every abstraction applied after a part of its body
# that does not use the parameter was reduced (an arm of a match is such an
# abstraction), which made a loop of yields grow; it no longer does.
export effect Thread: fork() yield() finish() end

type ThreadQueue: front back end

export spawn(work):
  match Thread.fork():
    True:
      done := work()
      Thread.finish()
    _: 0
  end
end

export threads(main):
  handle main() with queue := ThreadQueue(Empty, Empty):
    Thread.fork():
      waiting := do(given):
        (value, next_queue) := given
        resumeWithState(value, next_queue)
      end
      resumeWithState(False, enqueue(queue, (True, waiting)))
    Thread.yield():
      waiting := do(given):
        (value, next_queue) := given
        resumeWithState(value, next_queue)
      end
      runNext(enqueue(queue, (0, waiting)))
    Thread.finish(): runNext(queue)
    return(result): afterMain(result, queue)
  end
end

enqueue(ThreadQueue(front, back), item): ThreadQueue(front, Link(item, back)) end

reverseInto(Empty, into): into end
reverseInto(Link(head, tail), into): reverseInto(tail, Link(head, into)) end

runNext(ThreadQueue(Link((value, next), rest), back)): next((value, ThreadQueue(rest, back))) end
runNext(ThreadQueue(Empty, Empty)): 0 end
runNext(ThreadQueue(Empty, Link(head, tail))): runNext(ThreadQueue(reverseInto(tail, Link(head, Empty)), Empty)) end
runNext(ThreadQueue(_, _)): 0 end

afterMain(result, ThreadQueue(Empty, Empty)): result end
afterMain(result, ThreadQueue(front, back)):
  giving := do(given):
    (value, rest) := given
    afterMain(value, rest)
  end
  runNext(ThreadQueue(front, Link((result, giving), back)))
end

# Input and output. An operation of Console or Files that no handler of the
# program takes is performed by the run command, or the session, in the order
# the program performs them, and the program goes on with the answer; a
# handler of the program takes them as it takes any other.
# Console.print(value) writes the value as a result is written, a text as its
# characters, then a line end, and gives the text it wrote. Console.readLine()
# gives Some(line), without the line end, or None at the end of the input.
# Files.read(path) gives the contents of the file as a text. Files.write(path,
# value) writes the value as print does, without a line end, and gives the
# text it wrote. When the outside world fails, FileError.cannotRead(path,
# reason) or FileError.cannotWrite(path, reason) is performed where the
# operation of Files was; resuming gives a value in place of the answer.
export effect Console: print(value) readLine() end
export effect Files: read(path) write(path, value) end
export effect FileError: cannotRead(path, reason) cannotWrite(path, reason) end

# Mutable cells handled by the outside world in source order, with integer
# handles so no raw pointers enter the net.
export type Cell: cellId of I64 end
export effect Cells: create(initial) read(cell) write(cell, value) end
export effect CellError: invalidCell(cell, reason) end

# Maps. A map from keys to values is a balanced binary search tree (AVL): the
# keys of a node's left map are less than its key and those of its right map
# greater, and the heights of the two differ by at most one, so finding,
# inserting and removing a key take steps in proportion to the logarithm of
# the number of keys. Keys are compared with < and =: numbers of one type,
# texts, or values of a type with methods of both. Map() is the empty map and
# Map("ann" 31, "bob" 27) the map that insert gives from it, key by key.
export enum Map of (K, V): Node(left, key of K, value of V, right, height) Leaf end

# The map with value at key, in place of the value an equal key had.
export insert(Leaf, key, value): Node(Leaf, key, value, Leaf, 1) end
export insert(Node(left, pivot, here, right, height), key, value):
  match:
    key < pivot: balanced(insert(left, key, value), pivot, here, right)
    key = pivot: Node(left, key, value, right, height)
    _: balanced(left, pivot, here, insert(right, key, value))
  end
end

# Some(the value at key), or None when the map has no such key.
export find(Leaf, _): None end
export find(Node(left, pivot, here, right, _), key):
  match:
    key < pivot: find(left, key)
    key = pivot: Some(here)
    _: find(right, key)
  end
end

# The map without key; the same map when it has no such key.
export remove(Leaf, _): Leaf end
export remove(Node(left, pivot, here, right, _), key):
  match:
    key < pivot: balanced(remove(left, key), pivot, here, right)
    key = pivot: joined(left, right)
    _: balanced(left, pivot, here, remove(right, key))
  end
end

# How many keys the map has.
export size(Leaf): 0 end
export size(Node(left, _, _, right, _)): size(left) + 1 + size(right) end

# The keys and the values as Lists, in the order of the keys.
export keys(entries of Map): keysBefore(entries, Empty) end
export values(entries of Map): valuesBefore(entries, Empty) end

keysBefore(Leaf, list): list end
keysBefore(Node(left, key, _, right, _), list): keysBefore(left, Link(key, keysBefore(right, list))) end

valuesBefore(Leaf, list): list end
valuesBefore(Node(left, _, value, right, _), list): valuesBefore(left, Link(value, valuesBefore(right, list))) end

# f(accumulator, key, value) for the keys in order.
export fold(Leaf, accumulator, _): accumulator end
export fold(Node(left, key, value, right, _), accumulator, f):
  fold(right, f(fold(left, accumulator, f), key, value), f)
end

export count(items of Map, predicate):
  fold(items, 0, do(counted, key, value):
    match predicate(key, value):
      True: counted + 1
      _: counted
    end
  end)
end

heightOf(Leaf): 0 end
heightOf(Node(_, _, _, _, height)): height end

# A node over left and right, whose heights differ by at most one.
node(left, key, value, right): nodeOfHeights(left, key, value, right, heightOf(left), heightOf(right)) end

nodeOfHeights(left, key, value, right, leftHeight, rightHeight):
  match:
    leftHeight < rightHeight: Node(left, key, value, right, rightHeight + 1)
    _: Node(left, key, value, right, leftHeight + 1)
  end
end

# A node over left and right, whose heights differ by at most two, turned so
# that they differ by at most one. The arms for a Leaf where a node is higher
# than the other side are never taken; they keep the functions from failing.
balanced(left, key, value, right): balancedOfHeights(left, key, value, right, heightOf(left), heightOf(right)) end

balancedOfHeights(left, key, value, right, leftHeight, rightHeight):
  match:
    leftHeight > rightHeight + 1: turnedRight(left, key, value, right)
    rightHeight > leftHeight + 1: turnedLeft(left, key, value, right)
    leftHeight < rightHeight: Node(left, key, value, right, rightHeight + 1)
    _: Node(left, key, value, right, leftHeight + 1)
  end
end

turnedRight(Node(lower, pivot, here, inner, _), key, value, right):
  match heightOf(lower) < heightOf(inner):
    True: turnedRightTwice(lower, pivot, here, inner, key, value, right)
    _: node(lower, pivot, here, node(inner, key, value, right))
  end
end
turnedRight(Leaf, key, value, right): node(Leaf, key, value, right) end

turnedRightTwice(lower, pivot, here, Node(innerLeft, middle, middleValue, innerRight, _), key, value, right):
  node(node(lower, pivot, here, innerLeft), middle, middleValue, node(innerRight, key, value, right))
end
turnedRightTwice(lower, pivot, here, Leaf, key, value, right):
  node(lower, pivot, here, node(Leaf, key, value, right))
end

turnedLeft(left, key, value, Node(inner, pivot, here, higher, _)):
  match heightOf(higher) < heightOf(inner):
    True: turnedLeftTwice(left, key, value, inner, pivot, here, higher)
    _: node(node(left, key, value, inner), pivot, here, higher)
  end
end
turnedLeft(left, key, value, Leaf): node(left, key, value, Leaf) end

turnedLeftTwice(left, key, value, Node(innerLeft, middle, middleValue, innerRight, _), pivot, here, higher):
  node(node(left, key, value, innerLeft), middle, middleValue, node(innerRight, pivot, here, higher))
end
turnedLeftTwice(left, key, value, Leaf, pivot, here, higher):
  node(node(left, key, value, Leaf), pivot, here, higher)
end

type SmallestEntry: key value rest end

# The map of the keys of left and of right, every key of left less than every key of right.
joined(left, Leaf): left end
joined(left, right of Map): joinedWithSmallest(left, takeSmallest(right)) end

joinedWithSmallest(left, SmallestEntry(key, value, rest)): balanced(left, key, value, rest) end

takeSmallest(Node(Leaf, key, value, right, _)): SmallestEntry(key, value, right) end
takeSmallest(Node(left, key, value, right, _)): liftSmallest(takeSmallest(left), key, value, right) end
takeSmallest(Leaf): SmallestEntry(Leaf, Leaf, Leaf) end

liftSmallest(SmallestEntry(smallKey, smallValue, trimmed), key, value, right):
  SmallestEntry(smallKey, smallValue, balanced(trimmed, key, value, right))
end

# Foreign function interface: generational handle and boundary error effect.
export type ForeignHandle: handleId of I64 handleGen of I64 end

export effect ForeignError: failed(operation, reason) end
`;
