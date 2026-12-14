<script lang="ts" module>
  export interface AttachmentProps {
    label: string
    href: string
  }
</script>

<script lang="ts">
  import { PaperclipIcon } from '@lucide/svelte'
  import { BlockStack, InlineStack, Link, SectionHeading } from '../../design-system'

  let { label, attachments }: { label: string; attachments: AttachmentProps[] } = $props()
</script>

{#if attachments.length}
  <BlockStack element="section" gap="small">
    <SectionHeading variant="minor">{label}</SectionHeading>
    <BlockStack element="ul" gap="tight">
      {#each attachments as attachment (attachment.href + attachment.label)}
        <InlineStack element="li" gap="small">
          <PaperclipIcon class="size-4 shrink-0" aria-hidden="true" />
          <Link href={attachment.href}>{attachment.label}</Link>
        </InlineStack>
      {/each}
    </BlockStack>
  </BlockStack>
{/if}
