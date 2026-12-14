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
  import { createCardForms } from './cardForms.svelte'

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

  const forms = createCardForms()

  type Ask = NeedsYouProps['asks'][number]
  type Delivery = NonNullable<NeedsYouProps['delivery']>
  type PushedBack = NonNullable<NeedsYouProps['pushedBack']>

  const answerForm = (ask: Ask) => ({ id: ask.id, title: 'Your answer was not sent', why: 'The Ask was answered or closed' })
  const deliveryForm = (delivery: Delivery) => ({ id: `delivery-${delivery.attempt}`, title: 'Your rejection was not sent', why: 'The delivery was decided' })
  const amendForm = (pushedBack: PushedBack) => ({ id: `pushed-back-${pushedBack.round}`, title: 'Your amendment was not sent', why: 'The request was amended or closed' })

  const onPage = $derived([
    ...(needs?.asks ?? []).map((ask) => answerForm(ask).id),
    ...(needs?.delivery ? [deliveryForm(needs.delivery).id] : []),
    ...(needs?.pushedBack ? [amendForm(needs.pushedBack).id] : []),
  ])

  keepFocus(() => (needs?.asks ?? []).map((ask) => ask.id).join())

  let editingRound = $state<number | null>(null)

  function answer(event: SubmitEvent, ask: Ask) {
    event.preventDefault()
    const form = answerForm(ask)
    forms.submit(form, () => onAnswerAsk(ask.id, forms.value(form, 'answer')))
  }

  const accept = (delivery: Delivery) => forms.submit(deliveryForm(delivery), () => onAcceptDelivery())

  function reject(event: SubmitEvent, delivery: Delivery) {
    event.preventDefault()
    const form = deliveryForm(delivery)
    forms.submit(form, () => onRejectDelivery(forms.value(form, 'reason')))
  }

  function amend(event: SubmitEvent, pushedBack: PushedBack) {
    event.preventDefault()
    const form = amendForm(pushedBack)
    forms.submit(form, () =>
      onAmendRequest({
        reply: forms.value(form, 'reply'),
        title: forms.value(form, 'title', pushedBack.title),
        request: forms.value(form, 'request', pushedBack.request),
      }),
    )
  }

  const nothing = $derived(!!needs && !needs.asks.length && !needs.outOfBudget && !needs.delivery && !needs.pushedBack)
</script>

{#each forms.lost(onPage) as notice (notice.id)}
  <Alert tone="warning" title={notice.title}>
    <BlockStack gap="small" align="start">
      <p>{notice.why} while you were writing. What you wrote:</p>
      {#each notice.fields as field (field.label)}
        <BlockStack gap="tight">
          <SecondaryText>{field.label}</SecondaryText>
          <p class="whitespace-pre-wrap">{field.text}</p>
        </BlockStack>
      {/each}
      <Button size="sm" variant="outline" onclick={() => forms.discard(notice.id)}>Dismiss</Button>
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
    {@const form = amendForm(pushedBack)}
    <Card tone="attention" title="Pushed back. The Floor needs more from you.">
      <SecondaryText>
        {pushedBack.station ?? 'The Floor'} pushed this back · <Timestamp {...pushedBack.pushed} /> · round {pushedBack.round} of {pushedBack.rounds}
      </SecondaryText>
      <Prose sanitizedHtml={pushedBack.textSanitizedHtml} />
      <form autocomplete="off" onsubmit={(event) => amend(event, pushedBack)}>
        <BlockStack gap="small" align="start">
          <Field class="w-full" invalid={pushedBack.error ? true : undefined}>
            <FieldLabel>Your reply</FieldLabel>
            <Textarea
              id="amend-reply"
              bind:value={() => forms.value(form, 'reply'), (text) => forms.write(form, 'reply', 'Your reply', text)}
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
                bind:value={() => forms.value(form, 'title', pushedBack.title), (text) => forms.write(form, 'title', 'Title', text)}
              />
            </Field>
            <Field class="w-full">
              <FieldLabel>Request</FieldLabel>
              <Textarea
                id="amend-request"
                bind:value={() => forms.value(form, 'request', pushedBack.request), (text) => forms.write(form, 'request', 'Request', text)}
              />
            </Field>
          {/if}
          <Button type="submit" size="sm" disabled={forms.busy(form)}>Send back to the Floor</Button>
        </BlockStack>
      </form>
    </Card>
  {/if}

  {#if needs.delivery}
    {@const delivery = needs.delivery}
    {@const form = deliveryForm(delivery)}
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
        <Button size="sm" disabled={forms.busy(form)} onclick={() => accept(delivery)}>Accept</Button>
      </BlockStack>
      <form autocomplete="off" onsubmit={(event) => reject(event, delivery)}>
        <BlockStack gap="small" align="start">
          <Field class="w-full" invalid={delivery.rejectError ? true : undefined}>
            <FieldLabel>What should change?</FieldLabel>
            <Textarea
              id="reject-reason"
              bind:value={() => forms.value(form, 'reason'), (text) => forms.write(form, 'reason', 'What should change?', text)}
              aria-invalid={delivery.rejectError ? 'true' : undefined}
              oninput={() => delivery.rejectError && onClearRejectError()}
            />
            <FieldError match={!!delivery.rejectError}>{delivery.rejectError}</FieldError>
          </Field>
          <Button type="submit" size="sm" variant="outline" disabled={forms.busy(form)}>Reject</Button>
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
    {@const form = answerForm(ask)}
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
        <form autocomplete="off" onsubmit={(event) => answer(event, ask)}>
          <BlockStack gap="small" align="start">
            <Field class="w-full" invalid={ask.error ? true : undefined}>
              <FieldLabel>Your answer</FieldLabel>
              <Textarea
                id="answer-{ask.id}"
                bind:value={() => forms.value(form, 'answer'), (text) => forms.write(form, 'answer', 'Your answer', text)}
                aria-invalid={ask.error ? 'true' : undefined}
                oninput={() => ask.error && onClearAskError(ask.id)}
              />
              <FieldError match={!!ask.error}>{ask.error}</FieldError>
            </Field>
            <Button type="submit" size="sm" disabled={forms.busy(form)}>Answer</Button>
          </BlockStack>
        </form>
      {/if}
    </Card>
  {/each}
</BlockStack>
{/if}
