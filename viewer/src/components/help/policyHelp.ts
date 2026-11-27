import type { Flow } from '../../model/session'
import type { Policy, PolicyDecision } from '../../trace/types.gen'

export interface HelpInfo {
  title: string
  summary: string
  detail: string
  scope?: string
}

function scopeOf(flow?: Flow): string | undefined {
  return flow ? `${flow.vm.type} #${flow.vm.id} · key ${flow.key}` : undefined
}

/** These explain the decision at request time, not the flow's current status. */
export function outcomeHelp(decision: PolicyDecision, flow?: Flow, winnerId = flow?.winnerDispatchId): HelpInfo {
  const base = { title: `Policy outcome · ${decision}`, scope: scopeOf(flow) }
  switch (decision) {
    case 'immediate': {
      const why = flow?.policy?.type === 'concurrent'
        ? 'Concurrent allows this call to run alongside other calls, even on the same key.'
        : flow?.policy?.type === 'restartable'
          ? 'Restartable lets the newest call take over. Older handlers keep running, but their callbacks can no longer update this ViewModel.'
          : flow?.policy?.type === 'droppable'
            ? 'There was no running call on this key for droppable to reuse.'
            : flow?.policy?.type === 'sequential'
              ? 'The sequential queue for this key was empty.'
              : 'This does not imply that no other calls were running.'
      return { ...base, summary: 'Run now', detail: `The policy lets this request dispatch without waiting in a queue or debounce window. ${why}` }
    }
    case 'dropped': {
      const winner = winnerId === undefined ? 'the running dispatch' : `dispatch #${winnerId}`
      return {
        ...base,
        summary: 'Reuse the running result',
        detail: `Another call on this key was already running. This request does not invoke its handler; its caller receives the result of ${winner}. “Dropped” is a scheduling decision, not an error.`,
      }
    }
    case 'queued':
      return {
        ...base,
        summary: 'Wait in queue',
        detail: 'Earlier calls on this key must finish first. This request keeps its place and invokes its own handler when its turn arrives. Sequential runs calls one at a time, in request order.',
      }
    case 'debounced': {
      const ms = flow?.policy?.debounceMs
      const window = ms === undefined ? 'the debounce window' : `${ms} ms without another call on this key`
      return {
        ...base,
        summary: 'Wait for a quiet window',
        detail: `Dispatch waits for ${window}. Each new call resets the timer. Only the latest request invokes its handler; callers grouped in this window receive that request’s result. This decision alone does not tell you which request eventually ran.`,
      }
    }
  }
}

export function policyHelp(policy: Policy, flow?: Flow): HelpInfo {
  const base = { title: `Run policy · ${policy.type}`, scope: scopeOf(flow) }
  switch (policy.type) {
    case 'concurrent':
      return { ...base, summary: 'Every call runs', detail: 'Calls run independently, even on the same key. Each can report its result, so results may arrive in a different order from the requests.' }
    case 'droppable':
      return { ...base, summary: 'The first call wins', detail: 'While a call is running on this key, new requests do not invoke their handler. Their callers share the running call’s result. A new call can run once it finishes.' }
    case 'sequential':
      return { ...base, summary: 'Every call, in order', detail: 'Calls on this key run one at a time, in request order. A new request waits until earlier calls finish, then invokes its own handler.' }
    case 'restartable':
      return {
        ...base,
        summary: 'The latest call wins',
        detail: 'A new request on this key invalidates older calls’ callbacks. Handlers already started keep running; their results no longer update this ViewModel.' +
          (policy.debounceMs ? ` With a ${policy.debounceMs} ms debounce window, each new call also resets the timer. Only the latest request dispatches after that quiet window; grouped callers share its result.` : ' With no debounce window, the new request dispatches immediately.'),
      }
  }
}

export function supersededHelp(flow?: Flow): HelpInfo {
  return {
    title: 'Result invalidation · superseded',
    summary: 'A newer request took over',
    detail: 'A newer request on this key made this result outdated. The handler completed, but its onState, onSuccess and onError callbacks were skipped. Its caller still receives the result. Restartable does not cancel a handler that has already started.',
    scope: scopeOf(flow),
  }
}
