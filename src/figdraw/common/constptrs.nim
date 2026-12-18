import std/isolation
import thetos/sharedptr

type ConstPtr*[T] = object ## Shared ownership with read-only access to the payload.
  owner: SharedPtr[T]

proc newConstPtr*[T](value: sink Isolated[T]): ConstPtr[T] =
  ConstPtr[T](owner: newSharedPtr(value))

func isNil*[T](p: ConstPtr[T]): bool {.inline.} =
  p.owner.isNil

func `[]`*[T](p: ConstPtr[T]): lent T {.inline.} =
  p.owner[]
