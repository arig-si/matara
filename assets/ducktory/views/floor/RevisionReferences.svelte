<script lang="ts" module>
  export interface SecretReference {
    name: string
    stations: string[]
    set: boolean
  }

  export interface ExtensionReference {
    identifier: string
    registered: boolean
  }
</script>

<script lang="ts">
  import { KeyRoundIcon, PuzzleIcon } from '@lucide/svelte'
  import { Badge, BlockStack, CardSection, IconMark, InlineStack, SecondaryText } from '../../design-system'

  let { secrets, extensions }: { secrets: SecretReference[]; extensions: ExtensionReference[] } = $props()
</script>

<CardSection title="Secrets and Extensions">
  {#if !secrets.length && !extensions.length}
    <SecondaryText>This Revision refers to no secrets and no Extensions.</SecondaryText>
  {/if}

  {#if secrets.length}
    <BlockStack element="ul" gap="small" aria-label="Secrets">
      {#each secrets as secret (secret.name)}
        <InlineStack element="li" gap="small">
          <IconMark icon={KeyRoundIcon} label="Secret" />
          <span>{secret.name}</span>
          <SecondaryText>used by {secret.stations.join(', ')}</SecondaryText>
          <Badge variant={secret.set ? 'success' : 'warning'}>{secret.set ? 'Set' : 'Not set'}</Badge>
        </InlineStack>
      {/each}
    </BlockStack>
  {/if}

  {#if extensions.length}
    <BlockStack element="ul" gap="small" aria-label="Extensions">
      {#each extensions as extension (extension.identifier)}
        <InlineStack element="li" gap="small">
          <IconMark icon={PuzzleIcon} label="Extension" />
          <span>{extension.identifier}</span>
          <Badge variant={extension.registered ? 'success' : 'warning'}>{extension.registered ? 'Registered' : 'Not registered'}</Badge>
        </InlineStack>
      {/each}
    </BlockStack>
  {/if}
</CardSection>
