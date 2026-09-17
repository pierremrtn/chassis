import { describe, expect, it } from 'vitest'

import { expandReprs, parseRepr } from './repr'

describe('parseRepr', () => {
  it('reads a freezed-style toString into fields', () => {
    expect(parseRepr('AppLocaleState(language: AsyncData<Language>(Language.en))')).toEqual({
      $type: 'AppLocaleState',
      language: { $type: 'AsyncData<Language>', value: 'Language.en' },
    })
  })

  it('nests loading/previous and typed literals', () => {
    expect(parseRepr('S(a: AsyncLoading<int>(previous: AsyncData<int>(3)), b: true, c: null, d: -1.5)')).toEqual({
      $type: 'S',
      a: { $type: 'AsyncLoading<int>', previous: { $type: 'AsyncData<int>', value: 3 } },
      b: true,
      c: null,
      d: -1.5,
    })
  })

  it('reads lists, maps, sets and unquoted strings with spaces', () => {
    expect(parseRepr('State(todos: [Todo(id: 1, title: Buy milk), Todo(id: 2, title: Call mom)], tags: {a: 1, b: x y}, seen: {1, 2})')).toEqual({
      $type: 'State',
      todos: [
        { $type: 'Todo', id: 1, title: 'Buy milk' },
        { $type: 'Todo', id: 2, title: 'Call mom' },
      ],
      tags: { $type: 'Map', a: 1, b: 'x y' },
      seen: [1, 2],
    })
  })

  it('keeps quoted strings whole, commas and parens included', () => {
    expect(parseRepr("M(text: 'a, (b): c', n: 2)")).toEqual({ $type: 'M', text: 'a, (b): c', n: 2 })
  })

  it('leaves opaque text alone', () => {
    expect(parseRepr("Instance of 'Foo'")).toBeUndefined()
    expect(parseRepr('red')).toBeUndefined()
    expect(parseRepr('Foo()')).toBeUndefined()
    expect(parseRepr('Foo(a: 1')).toBeUndefined()
  })
})

describe('expandReprs', () => {
  it('replaces $repr objects by their structure, keeping the encoded $type', () => {
    expect(
      expandReprs({
        $type: '_$Impl',
        $repr: 'AppLocaleState(language: AsyncData<Language>(Language.en))',
      }),
    ).toEqual({ $type: '_$Impl', language: { $type: 'AsyncData<Language>', value: 'Language.en' } })
  })

  it('passes toJson values and opaque reprs through', () => {
    const v = { $type: 'TodoState', todos: { $type: 'AsyncData<List<Todo>>', value: [{ $type: 'Todo', id: 'a' }] }, at: { $type: 'DateTime', $repr: '2026-01-01T00:00:00Z' } }
    expect(expandReprs(v)).toEqual(v)
  })
})
