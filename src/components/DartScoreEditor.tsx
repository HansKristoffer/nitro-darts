import { useState } from 'react'
import { cn, Pressable } from '@hanskristoffer/nitro-kit'
import { Text, View } from '@nucss/nitro-ui'
import { ActionButton } from '~/components/ActionButton'
import type { EvalDartEntry, ScoreMultiplier } from '~/darts/visit'

const SEGMENTS = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20] as const

export interface DartScoreEditorProps {
  /** When provided, edits an existing dart (preserving camera ground truth). When omitted, acts as a manual dart entry pad. */
  dart?: EvalDartEntry | null
  title?: string
  subtitle?: string
  onApply: (segment: number, multiplier: ScoreMultiplier) => void
  onClose?: () => void
  compact?: boolean
}

export function DartScoreEditor({
  dart,
  title,
  subtitle,
  onApply,
  onClose,
  compact = false,
}: DartScoreEditorProps) {
  const [multiplier, setMultiplier] = useState<ScoreMultiplier>(
    dart ? (dart.multiplier === 0 ? 1 : dart.multiplier) : 1
  )

  const headerTitle =
    title ??
    (dart
      ? `Fix Dart ${dart.slot}${dart.detected ? ` (cam: ${dart.detected.label})` : ''}`
      : 'Manual Throw Entry')

  return (
    <View
      className={cn(
        'flex flex-col rounded-2xl bg-surface border gap-2.5',
        dart ? 'border-warning' : 'border-border',
        compact ? 'p-2.5' : 'p-3.5'
      )}
    >
      <View className="flex flex-row items-center justify-between gap-2">
        <View className="flex flex-col flex-1 gap-0.5">
          <Text
            numberOfLines={1}
            className={cn('text-xs font-bold uppercase', dart ? 'text-warning' : 'text-muted')}
          >
            {headerTitle}
          </Text>
          {subtitle ? (
            <Text className="text-muted text-xs">{subtitle}</Text>
          ) : dart?.detected ? (
            <Text className="text-muted text-xs">Corrections save a photo of the board.</Text>
          ) : null}
        </View>
        {onClose ? (
          <Pressable onPress={onClose} className="btn-press rounded-lg bg-surface-secondary px-2.5 py-1">
            <Text numberOfLines={1} className="text-muted text-xs font-semibold">
              Close
            </Text>
          </Pressable>
        ) : null}
      </View>

      {/* Multiplier & special beds */}
      <View className="flex flex-row gap-1.5">
        {(
          [
            { label: 'Single', short: 'S', value: 1 as const },
            { label: 'Double', short: 'D', value: 2 as const },
            { label: 'Treble', short: 'T', value: 3 as const },
          ] as const
        ).map((opt) => (
          <Pressable
            key={opt.short}
            onPress={() => setMultiplier(opt.value)}
            className={cn(
              'flex flex-col btn-press flex-1 rounded-xl border h-11 items-center justify-center',
              multiplier === opt.value
                ? opt.value === 3
                  ? 'bg-gold border-gold'
                  : opt.value === 2
                    ? 'bg-success border-success'
                    : 'bg-accent border-accent'
                : 'bg-surface-secondary border-border'
            )}
          >
            <Text
              numberOfLines={1}
              className={cn(
                'text-sm font-bold',
                multiplier === opt.value ? 'text-background' : 'text-foreground'
              )}
            >
              {compact ? opt.short : opt.label}
            </Text>
          </Pressable>
        ))}

        <Pressable
          onPress={() => onApply(25, 1)}
          className="flex flex-col btn-press rounded-xl border border-success bg-success-soft px-2.5 h-11 items-center justify-center"
        >
          <Text numberOfLines={1} className="text-success text-sm font-bold">
            25
          </Text>
        </Pressable>
        <Pressable
          onPress={() => onApply(25, 2)}
          className="flex flex-col btn-press rounded-xl border border-danger bg-danger-soft px-2.5 h-11 items-center justify-center"
        >
          <Text numberOfLines={1} className="text-danger text-sm font-bold">
            BULL
          </Text>
        </Pressable>
        <Pressable
          onPress={() => onApply(0, 0)}
          className="flex flex-col btn-press rounded-xl border border-border bg-background px-2.5 h-11 items-center justify-center"
        >
          <Text numberOfLines={1} className="text-muted text-sm font-bold">
            MISS
          </Text>
        </Pressable>
      </View>

      {/* 1..20 grid */}
      <View className="flex flex-col gap-1.5">
        {[0, 5, 10, 15].map((rowOffset) => (
          <View key={rowOffset} className="flex flex-row gap-1.5">
            {SEGMENTS.slice(rowOffset, rowOffset + 5).map((seg) => {
              const selected = dart ? dart.segment === seg && dart.multiplier === multiplier : false
              return (
                <Pressable
                  key={seg}
                  onPress={() => onApply(seg, multiplier)}
                  className={cn(
                    'flex flex-col btn-press flex-1 rounded-xl border items-center justify-center',
                    compact ? 'h-11' : 'h-[54px]',
                    selected
                      ? 'bg-gold-soft border-gold'
                      : 'bg-surface-secondary border-surface-secondary'
                  )}
                >
                  <Text
                    numberOfLines={1}
                    className={cn(
                      compact ? 'text-base' : 'text-[25px]',
                      'display-type',
                      selected ? 'text-gold' : 'text-foreground'
                    )}
                  >
                    {seg}
                  </Text>
                </Pressable>
              )
            })}
          </View>
        ))}
      </View>

      {dart?.corrected && dart.detected ? (
        <ActionButton
          size="sm"
          label={`Reset to camera (${dart.detected.label})`}
          onPress={() =>
            onApply(
              Math.round(dart.detected!.segment),
              Math.max(0, Math.min(3, Math.round(dart.detected!.multiplier))) as ScoreMultiplier
            )
          }
        />
      ) : null}
    </View>
  )
}
