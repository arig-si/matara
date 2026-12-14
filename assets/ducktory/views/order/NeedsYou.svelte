<script lang="ts" module>
  import type { Moment, SanitizedHtml } from '../../design-system'
  import type { AttachmentProps } from './Attachments.svelte'

  export interface NeedsYouProps {
    asks: { id: string; station: string | null; asked: Moment; textSanitizedHtml: SanitizedHtml; stoppedTitle: string | null }[]
    outOfBudget: { spent: string; budget: string; paused: Moment | null; stopped: string[] } | null
    delivery: {
      station: string | null
      attempt: number
      returned: Moment
      resultSanitizedHtml: SanitizedHtml | null
      attachments: AttachmentProps[]
    } | null
    pushedBack: { station: string | null; pushed: Moment; round: number; rounds: number; textSanitizedHtml: SanitizedHtml } | null
  }
</script>

<script lang="ts">
  import {
    Alert,
    BlockStack,
    Button,
    Card,
    Expandable,
    InlineStack,
    Prose,
    SecondaryText,
    SectionHeading,
    Timestamp,
  } from '../../design-system'
  import Attachments from './Attachments.svelte'

  interface Props {
    needs: NeedsYouProps
    onRaiseBudget: () => void
    onCancelOrder: () => void
  }

  let { needs, onRaiseBudget, onCancelOrder }: Props = $props()

  const nothing = $derived(!needs.asks.length && !needs.outOfBudget && !needs.delivery && !needs.pushedBack)
</script>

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
      {#if ask.stoppedTitle}
        <Alert tone="warning">Stopped until you answer: {ask.stoppedTitle}</Alert>
      {:else}
        <SecondaryText>No work stops while this waits.</SecondaryText>
      {/if}
    </Card>
  {/each}
</BlockStack>
