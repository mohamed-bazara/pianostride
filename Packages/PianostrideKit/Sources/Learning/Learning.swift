// Learning - pure, deterministic learning logic without UI, audio or storage.
//
// Content:
// - Curriculum.swift / LessonStep.swift / CurriculumValidator.swift / CurriculumError.swift: Learning path schema (JSON)
// - CardID.swift / TheoryNames.swift: Card IDs, tone/key/scale names in content files
// - SeededRandom.swift: deterministic randomness for planners and generators
// - Scoring.swift: attempt results, stars, mastery (medals)
// - Feedback.swift: library of rules for 1–2 concrete hints after a run
// - SpacedRepetition.swift: Fact cards (FSRS-like), piece-by-piece review, weakness weights
// - DailyPlanner.swift: daily plan "Today's turn"
// - Gamification.swift: XP, level, weekly streak, badges
// - Games/: Note Flash, hearing, rhythm, chord flash, sheet music playing, scales, improvisation,
//   accompaniment
// - LessonRunner.swift: Lesson state machine and progress/unlocked model
//
// Why no persistence and no clock here? All functions receive a date, calendar (time zone), and random seed
// from outside. This makes planners, series, and generators in tests exactly reproducible, and
// persistence/app decide for themselves when "now" is.
