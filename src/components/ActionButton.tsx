import { cn, Pressable } from '@hanskristoffer/nitro-kit'
import { Text } from '@nucss/nitro-ui'

export interface ActionButtonProps {
  label: string
  onPress: () => void
  variant?: 'primary' | 'secondary' | 'danger' | 'active'
  disabled?: boolean
  className?: string
}

const VARIANT_CLASSES: Record<NonNullable<ActionButtonProps['variant']>, string> = {
  primary: 'bg-accent border-accent',
  secondary: 'bg-surface-secondary border-border',
  danger: 'bg-danger-soft border-danger',
  active: 'bg-success-soft border-success',
}

const TEXT_CLASSES: Record<NonNullable<ActionButtonProps['variant']>, string> = {
  primary: 'text-background font-semibold',
  secondary: 'text-foreground font-medium',
  danger: 'text-danger font-semibold',
  active: 'text-success font-semibold',
}

export function ActionButton({
  label,
  onPress,
  variant = 'secondary',
  disabled = false,
  className,
}: ActionButtonProps) {
  return (
    <Pressable
      onPress={onPress}
      disabled={disabled}
      disabledClassName="opacity-40"
      className={cn(
        'btn-press rounded-xl border px-3.5 py-2.5 items-center justify-center',
        VARIANT_CLASSES[variant],
        className
      )}
    >
      <Text className={cn('text-sm', TEXT_CLASSES[variant])}>{label}</Text>
    </Pressable>
  )
}
