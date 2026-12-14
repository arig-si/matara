<script lang="ts" module>
  import type { Moment, SanitizedHtml } from '../../design-system'

  export interface RequestProps {
    requestSanitizedHtml: SanitizedHtml | null
    understandingSanitizedHtml: SanitizedHtml | null
    rounds: {
      round: number
      rounds: number
      pushed: Moment
      textSanitizedHtml: SanitizedHtml
      replied: Moment
      replySanitizedHtml: SanitizedHtml
    }[]
  }
</script>

<script lang="ts">
  import { BlockStack, Card, Collapsible, CollapsiblePanel, CollapsibleTrigger, Expandable, Prose, SecondaryText, SectionHeading, Separator, Timestamp } from '../../design-system'

  let { request }: { request: RequestProps } = $props()
</script>

<Card title="Request">
  {#if request.requestSanitizedHtml}
    <Expandable moreLabel="Show the full request"><Prose sanitizedHtml={request.requestSanitizedHtml} /></Expandable>
  {:else}
    <SecondaryText>No request was written.</SecondaryText>
  {/if}

  {#if request.understandingSanitizedHtml}
    <Separator />
    <BlockStack element="section" gap="small">
      <SectionHeading variant="minor">The Floor's understanding</SectionHeading>
      <Prose sanitizedHtml={request.understandingSanitizedHtml} />
    </BlockStack>
  {/if}

  {#if request.rounds.length}
    <Separator />
    <Collapsible>
      <CollapsibleTrigger>
        {request.rounds.length === 1 ? 'Earlier round with the Floor' : `${request.rounds.length} earlier rounds with the Floor`}
      </CollapsibleTrigger>
      <CollapsiblePanel>
        {#each request.rounds as round (round.round)}
          <BlockStack element="section" gap="small">
            <SectionHeading variant="minor">Round {round.round} of {round.rounds}, the Floor</SectionHeading>
            <SecondaryText><Timestamp {...round.pushed} /></SecondaryText>
            <Prose sanitizedHtml={round.textSanitizedHtml} />
          </BlockStack>
          <BlockStack element="section" gap="small">
            <SectionHeading variant="minor">Your reply</SectionHeading>
            <SecondaryText><Timestamp {...round.replied} /></SecondaryText>
            <Prose sanitizedHtml={round.replySanitizedHtml} />
          </BlockStack>
        {/each}
      </CollapsiblePanel>
    </Collapsible>
  {/if}
</Card>
