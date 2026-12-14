<script lang="ts" module>
  import type { Moment, SanitizedHtml } from '../../design-system'
  import type { AttachmentProps } from './Attachments.svelte'

  export interface OutcomeProps {
    status: 'none' | 'delivered' | 'accepted' | 'cancelled'
    attempt: number | null
    delivered: Moment | null
    decided: Moment | null
    resultSanitizedHtml: SanitizedHtml | null
    attachments: AttachmentProps[]
    cancelReason: string | null
    rejected: {
      attempt: number
      delivered: Moment
      decided: Moment
      resultSanitizedHtml: SanitizedHtml | null
      reason: string | null
    }[]
  }
</script>

<script lang="ts">
  import { Badge, BlockStack, Card, Expandable, InlineStack, Prose, SecondaryText, SectionHeading, Separator, Timestamp } from '../../design-system'
  import Attachments from './Attachments.svelte'

  let { outcome }: { outcome: OutcomeProps } = $props()

  const delivered = $derived(outcome.status === 'delivered' || outcome.status === 'accepted')
  const nothing = $derived(outcome.status === 'none' && !outcome.rejected.length)
</script>

{#snippet marks()}
  {#if outcome.status === 'delivered'}
    <Badge variant="warning">Waiting for your review</Badge>
  {:else if outcome.status === 'accepted'}
    <Badge variant="success">Accepted</Badge>
  {/if}
{/snippet}

{#snippet result(sanitizedHtml: SanitizedHtml)}
  <Expandable moreLabel="Show the full result"><Prose {sanitizedHtml} /></Expandable>
{/snippet}

<Card id="outcome" title="Outcome" {marks} class="scroll-mt-20">
  {#if nothing}
    <SecondaryText>Nothing has been delivered yet.</SecondaryText>
  {/if}

  {#if delivered}
    <InlineStack gap="tight">
      {#if outcome.attempt}<SecondaryText>Attempt {outcome.attempt}</SecondaryText>{/if}
      {#if outcome.delivered}<SecondaryText>· delivered <Timestamp {...outcome.delivered} /></SecondaryText>{/if}
      {#if outcome.status === 'accepted' && outcome.decided}
        <SecondaryText>· accepted <Timestamp {...outcome.decided} /></SecondaryText>
      {/if}
    </InlineStack>
    {#if outcome.resultSanitizedHtml}
      {#key outcome.attempt}{@render result(outcome.resultSanitizedHtml)}{/key}
    {:else}
      <SecondaryText>No result was written.</SecondaryText>
    {/if}
    <Attachments label="Attachments" attachments={outcome.attachments} />
  {/if}

  {#if outcome.status === 'cancelled'}
    <BlockStack element="section" gap="small">
      <SectionHeading variant="minor">Why it was cancelled</SectionHeading>
      {#if outcome.cancelReason}
        <p class="whitespace-pre-wrap">{outcome.cancelReason}</p>
      {:else}
        <SecondaryText>No reason was recorded.</SecondaryText>
      {/if}
    </BlockStack>
  {/if}

  {#each outcome.rejected as delivery (delivery.attempt)}
    <Separator />
    <BlockStack element="section" gap="small">
      <InlineStack gap="small">
        <SectionHeading variant="minor">Attempt {delivery.attempt}</SectionHeading>
        <Badge>Rejected</Badge>
      </InlineStack>
      <InlineStack gap="tight">
        <SecondaryText>Delivered <Timestamp {...delivery.delivered} /></SecondaryText>
        <SecondaryText>· rejected <Timestamp {...delivery.decided} /></SecondaryText>
      </InlineStack>
      {#if delivery.resultSanitizedHtml}{@render result(delivery.resultSanitizedHtml)}{/if}
      {#if delivery.reason}
        <SectionHeading variant="minor">Why you rejected it</SectionHeading>
        <p class="whitespace-pre-wrap">{delivery.reason}</p>
      {/if}
    </BlockStack>
  {/each}
</Card>
