<script lang="ts" module>
  import type { Moment, SanitizedHtml } from '../../design-system'
  import type { AttachmentProps } from './Attachments.svelte'

  export interface NeedsYouProps {
    asks: {
      id: string
      station: string | null
      asked: Moment
      textSanitizedHtml: SanitizedHtml
      stoppedTitle: string | null
      answerSanitizedHtml: SanitizedHtml | null
      error: string | null
    }[]
    outOfBudget: { spent: string; budget: string; paused: Moment | null; stopped: string[] } | null
    delivery: {
      station: string | null
      attempt: number
      returned: Moment
      resultSanitizedHtml: SanitizedHtml | null
      attachments: AttachmentProps[]
      acceptError: string | null
      rejectError: string | null
    } | null
    pushedBack: {
      station: string | null
      pushed: Moment
      round: number
      rounds: number
      textSanitizedHtml: SanitizedHtml
      title: string
      request: string
      error: string | null
    } | null
  }
</script>

<script lang="ts">
  import {
    Alert,
    BlockStack,
    Button,
    Card,
    Expandable,
    Field,
    FieldError,
    FieldLabel,
    InlineStack,
    Input,
    Prose,
    SecondaryText,
    SectionHeading,
    Textarea,
    Timestamp,
  } from '../../design-system'
  import { keepFocus } from '../shared/keepFocus.svelte'
  import Attachments from './Attachments.svelte'

  interface Props {
    needs: NeedsYouProps | null
    onRaiseBudget: () => void
    onCancelOrder: () => void
    onAnswerAsk: (id: string, answer: string) => Promise<{ sent: boolean } | undefined>
    onClearAskError: (id: string) => void
    onAcceptDelivery: () => Promise<{ sent: boolean } | undefined>
    onRejectDelivery: (reason: string) => Promise<{ sent: boolean } | undefined>
    onClearRejectError: () => void
    onAmendRequest: (amendment: { reply: string; title: string; request: string }) => Promise<{ sent: boolean } | undefined>
    onClearAmendError: () => void
  }

  let { needs, onRaiseBudget, onCancelOrder, onAnswerAsk, onClearAskError, onAcceptDelivery, onRejectDelivery, onClearRejectError, onAmendRequest, onClearAmendError }: Props = $props()

  let drafts = $state<Record<string, string>>({})
  let sending = $state<Record<string, boolean>>({})
  let deciding = $state(false)

  const rejectKey = $derived(needs?.delivery ? `reject-${needs.delivery.attempt}` : null)

  async function decide(send: (key: string) => Promise<{ sent: boolean } | undefined>) {
    const key = rejectKey
    if (deciding || !key) return
    deciding = true
    sending[key] = true
    try {
      const response = await send(key)
      if (response?.sent) delete drafts[key]
    } finally {
      sending[key] = false
      deciding = false
    }
  }

  const accept = () => decide(() => onAcceptDelivery())

  let editingRound = $state<number | null>(null)
  let amending = $state(false)

  async function amend(event: SubmitEvent) {
    event.preventDefault()
    const pushedBack = needs?.pushedBack
    const key = amendKey
    if (amending || !key || !pushedBack) return
    const keys = [`${key}-reply`, `${key}-title`, `${key}-request`]
    amending = true
    for (const entry of keys) sending[entry] = true
    try {
      const response = await onAmendRequest({
        reply: drafts[keys[0]] ?? '',
        title: drafts[keys[1]] ?? pushedBack.title,
        request: drafts[keys[2]] ?? pushedBack.request,
      })
      if (response?.sent) for (const entry of keys) delete drafts[entry]
    } finally {
      for (const entry of keys) sending[entry] = false
      amending = false
    }
  }

  function notSent(key: string) {
    if (key.startsWith('reject-')) return { title: 'Your rejection was not sent', why: 'The delivery was decided' }
    if (key.startsWith('amend-')) {
      const what = key.endsWith('-title') ? 'Your new title' : key.endsWith('-request') ? 'Your edited request' : 'Your reply'
      return { title: `${what} was not sent`, why: 'The request was amended or closed' }
    }
    return { title: 'Your answer was not sent', why: 'The Ask was answered or closed' }
  }

  function reject(event: SubmitEvent) {
    event.preventDefault()
    decide((key) => onRejectDelivery(drafts[key] ?? ''))
  }

  keepFocus(() => (needs?.asks ?? []).map((ask) => ask.id).join())

  const amendKey = $derived(needs?.pushedBack ? `amend-${needs.pushedBack.round}` : null)
  const amendKeys = $derived(amendKey ? [`${amendKey}-reply`, `${amendKey}-title`, `${amendKey}-request`] : [])
  const onPage = $derived(new Set([...(needs?.asks ?? []).map((ask) => ask.id), rejectKey, ...amendKeys]))
  const lost = $derived(Object.entries(drafts).filter(([key, text]) => text?.trim() && !onPage.has(key) && !sending[key]))

  async function send(event: SubmitEvent, id: string) {
    event.preventDefault()
    if (sending[id]) return
    sending[id] = true
    try {
      const response = await onAnswerAsk(id, drafts[id] ?? '')
      if (response?.sent) delete drafts[id]
    } finally {
      sending[id] = false
    }
  }

  const nothing = $derived(!!needs && !needs.asks.length && !needs.outOfBudget && !needs.delivery && !needs.pushedBack)
</script>

{#each lost as [key, text] (key)}
  <Alert tone="warning" title={notSent(key).title}>
    <BlockStack gap="small" align="start">
      <p>{notSent(key).why} while you were writing. What you wrote:</p>
      <p class="whitespace-pre-wrap">{text}</p>
      <Button size="sm" variant="outline" onclick={() => delete drafts[key]}>Dismiss</Button>
    </BlockStack>
  </Alert>
{/each}

{#if needs}
<BlockStack element="section" gap="medium" aria-labelledby="needs-you-title">
  <SectionHeading id="needs-you-title">Needs you</SectionHeading>

  {#if nothing}
    <SecondaryText>Nothing needs you right now.</SecondaryText>
  {/if}

  {#if needs.pushedBack}
    {@const pushedBack = needs.pushedBack}
    <Card tone="attention" title="Pushed back. The Floor needs more from you.">
      <SecondaryText>
        {pushedBack.station ?? 'The Floor'} pushed this back · <Timestamp {...pushedBack.pushed} /> · round {pushedBack.round} of {pushedBack.rounds}
      </SecondaryText>
      <Prose sanitizedHtml={pushedBack.textSanitizedHtml} />
      <form autocomplete="off" onsubmit={amend}>
        <BlockStack gap="small" align="start">
          <Field class="w-full" invalid={pushedBack.error ? true : undefined}>
            <FieldLabel>Your reply</FieldLabel>
            <Textarea
              id="amend-reply"
              bind:value={drafts[`amend-${pushedBack.round}-reply`]}
              aria-invalid={pushedBack.error ? 'true' : undefined}
              oninput={() => pushedBack.error && onClearAmendError()}
            />
            <FieldError match={!!pushedBack.error}>{pushedBack.error}</FieldError>
          </Field>
          <Button variant="link" aria-expanded={editingRound === pushedBack.round} onclick={() => (editingRound = editingRound === pushedBack.round ? null : pushedBack.round)}>Edit the request</Button>
          {#if editingRound === pushedBack.round}
            <Field class="w-full">
              <FieldLabel>Title</FieldLabel>
              <Input
                id="amend-title"
                bind:value={() => drafts[`amend-${pushedBack.round}-title`] ?? pushedBack.title, (value) => (drafts[`amend-${pushedBack.round}-title`] = value)}
              />
            </Field>
            <Field class="w-full">
              <FieldLabel>Request</FieldLabel>
              <Textarea
                id="amend-request"
                bind:value={() => drafts[`amend-${pushedBack.round}-request`] ?? pushedBack.request, (value) => (drafts[`amend-${pushedBack.round}-request`] = value)}
              />
            </Field>
          {/if}
          <Button type="submit" size="sm" disabled={amending}>Send back to the Floor</Button>
        </BlockStack>
      </form>
    </Card>
  {/if}

  {#if needs.delivery}
    {@const delivery = needs.delivery}
    <Card tone="attention" title="Delivered. Review the result.">
      <SecondaryText>
        {delivery.station ?? 'The Floor'} delivered attempt {delivery.attempt} · <Timestamp {...delivery.returned} />
      </SecondaryText>
      {#if delivery.resultSanitizedHtml}
        <Expandable moreLabel="Show the full result">
          <Prose sanitizedHtml={delivery.resultSanitizedHtml} />
        </Expandable>
      {:else}
        <SecondaryText>No result was written.</SecondaryText>
      {/if}
      <Attachments label="Attachments" attachments={delivery.attachments} />
      <BlockStack gap="small" align="start">
        {#if delivery.acceptError}<Alert tone="destructive">{delivery.acceptError}</Alert>{/if}
        <Button size="sm" disabled={deciding} onclick={accept}>Accept</Button>
      </BlockStack>
      <form autocomplete="off" onsubmit={reject}>
        <BlockStack gap="small" align="start">
          <Field class="w-full" invalid={delivery.rejectError ? true : undefined}>
            <FieldLabel>What should change?</FieldLabel>
            <Textarea
              id="reject-reason"
              bind:value={drafts[`reject-${delivery.attempt}`]}
              aria-invalid={delivery.rejectError ? 'true' : undefined}
              oninput={() => delivery.rejectError && onClearRejectError()}
            />
            <FieldError match={!!delivery.rejectError}>{delivery.rejectError}</FieldError>
          </Field>
          <Button type="submit" size="sm" variant="outline" disabled={deciding}>Reject</Button>
        </BlockStack>
      </form>
    </Card>
  {/if}

  {#if needs.outOfBudget}
    {@const budget = needs.outOfBudget}
    <Card tone="attention" title="Out of budget, work has stopped.">
      <InlineStack gap="tight">
        <SecondaryText>{budget.spent} spent of a {budget.budget} budget</SecondaryText>
        {#if budget.paused}
          <SecondaryText>· since <Timestamp {...budget.paused} /></SecondaryText>
        {/if}
      </InlineStack>
      {#if budget.stopped.length}
        <Alert tone="warning">Stopped unfinished: {budget.stopped.join(', ')}</Alert>
      {/if}
      <InlineStack gap="small">
        <Button size="sm" onclick={onRaiseBudget}>Raise budget</Button>
        <Button size="sm" variant="outline" onclick={onCancelOrder}>Cancel</Button>
      </InlineStack>
    </Card>
  {/if}

  {#each needs.asks as ask (ask.id)}
    <Card tone="attention" title="{ask.station ?? 'Someone'} asks">
      <SecondaryText><Timestamp {...ask.asked} /></SecondaryText>
      <Prose sanitizedHtml={ask.textSanitizedHtml} />
      {#if ask.answerSanitizedHtml}
        <BlockStack element="section" gap="small">
          <SectionHeading variant="minor">Your answer</SectionHeading>
          <Prose sanitizedHtml={ask.answerSanitizedHtml} />
        </BlockStack>
      {:else}
        {#if ask.stoppedTitle}
          <Alert tone="warning">Stopped until you answer: {ask.stoppedTitle}</Alert>
        {:else}
          <SecondaryText>No work stops while this waits.</SecondaryText>
        {/if}
        <form autocomplete="off" onsubmit={(event) => send(event, ask.id)}>
          <BlockStack gap="small" align="start">
            <Field class="w-full" invalid={ask.error ? true : undefined}>
              <FieldLabel>Your answer</FieldLabel>
              <Textarea
                id="answer-{ask.id}"
                bind:value={drafts[ask.id]}
                aria-invalid={ask.error ? 'true' : undefined}
                oninput={() => ask.error && onClearAskError(ask.id)}
              />
              <FieldError match={!!ask.error}>{ask.error}</FieldError>
            </Field>
            <Button type="submit" size="sm" disabled={sending[ask.id]}>Answer</Button>
          </BlockStack>
        </form>
      {/if}
    </Card>
  {/each}
</BlockStack>
{/if}
