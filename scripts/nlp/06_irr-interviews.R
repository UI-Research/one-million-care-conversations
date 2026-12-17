# Compare Bree's coding of two interviews (her 11-17 NVivo export, codebook v7)
# with the model coding of the same interviews.
#
#   python  scripts/nlp/02_code-text.py --model sonnet --tasks transcripts \
#     --files grp-lf_00000_othr_20260811,ind-lf_00000_othr_20260819 \
#     --codebook data/processed/codebook_v7.csv --tag irr-v7-r2
#   Rscript scripts/nlp/06_irr-interviews.R
#
# Bree highlights excerpts of any length, so her excerpts and the models' units
# are placed on the interview text by character position. Every run is scored on
# the same units, those of the newest run (a turn in the group conversation, a
# whole answer in the one-on-one interview): an earlier run that coded single
# turns has its codes pooled within the answer. An excerpt and a unit are linked
# when they share at least half of the shorter one.

suppressPackageStartupMessages({
  library(tidyverse)
  library(readxl)
  library(here)
})

# round 1: first prompt, one turn at a time. round 2: codebook cells moved back,
# person codes once per participant, whole answers in the one-on-one interview
runs <- c(Sonnet_r1 = "20261216_claude-sonnet-5_medium_irr-v7",
          Opus_r1   = "20261216_claude-opus-5-5_medium_irr-v7",
          Sonnet_r2 = "20261216_claude-sonnet-5_medium_irr-v7-r2")
run_dir <- \(run) here("data/processed/llm-coding", run)
codebook <- read_csv(here("data/processed/codebook_v7.csv"), show_col_types = FALSE)
domain_of <- set_names(codebook$domain, codebook$code)
set.seed(20261216)

# ---- text positions ----------------------------------------------------------

# text as compared: letters and digits only, no timestamps or list numbers
text_key <- function(x) {
  x |>
    str_remove_all("\\[\\d{1,2}:\\d{2}:\\d{2}\\]") |>
    str_remove_all("(?m)^\\s*\\d{1,2}\\.\\s+") |>
    str_to_lower() |>
    str_remove_all("[\\W_]+")
}

units_dir <- run_dir(runs[["Sonnet_r2"]])
segments <- read_csv(file.path(units_dir, "segments.csv"), show_col_types = FALSE)
unit_turns <- read_csv(file.path(units_dir, "turns.csv"), show_col_types = FALSE) |>
  mutate(key = text_key(turns)) |>
  filter(key != "")

full_text <- map_chr(set_names(unique(segments$file)), \(f) {
  path <- list.files(here("data/raw/interview-transcripts"), pattern = str_c("^", f, "\\s*\\.docx$"), full.names = TRUE)
  system2("pandoc", c(shQuote(path), "-t", "plain", "--wrap=none"), stdout = TRUE) |>
    str_c(collapse = "\n") |>
    text_key()
})

# passages come in order, so each is searched for after the end of the one before
place <- function(d) {
  d |>
    group_by(file) |>
    group_modify(\(d, g) {
      text <- full_text[[g$file]]
      from <- 1
      start <- map_int(d$key, \(k) {
        at <- str_locate(str_sub(text, from), fixed(k))[1]
        if (is.na(at)) cli::cli_abort("A passage was not found in {g$file}")
        pos <- from + at - 1L
        from <<- pos + nchar(k)
        as.integer(pos)
      })
      mutate(d, start = start, end = start + nchar(key) - 1L)
    }) |>
    ungroup()
}
turns <- place(unit_turns)
units <- turns |> summarise(unit_chars = sum(nchar(key)), .by = c(file, segment_id))

nvivo <- read_excel(here("data/raw/human-coding/Bree IRR Check 11-17.xlsx"),
                    col_names = c("code", "path", "text", "source"), skip = 1, col_types = "text") |>
  mutate(code = str_remove_all(code, "\\s"))
if (!setequal(nvivo$code[str_starts(nvivo$path, "Codes")], codebook$code)) {
  cli::cli_abort("Bree's NVivo codes and codebook_v7.csv are not the same list")
}

excerpts <- nvivo |>
  filter(!is.na(text)) |>
  mutate(key = text_key(text), excerpt_id = row_number()) |>
  cross_join(tibble(file = names(full_text))) |>
  mutate(start = map2_int(file, key, \(f, k) str_locate(full_text[[f]], fixed(k))[1]),
         end = start + nchar(key) - 1L) |>
  filter(!is.na(start))
if (nrow(excerpts) != sum(!is.na(nvivo$text))) {
  cli::cli_abort("{nrow(excerpts)} of {sum(!is.na(nvivo$text))} excerpts were placed in exactly one interview")
}

overlap <- function(x, id) {
  inner_join(x, select(turns, file, segment_id, t_start = start, t_end = end),
             by = "file", relationship = "many-to-many") |>
    mutate(shared = pmax(0, pmin(end, t_end) - pmax(start, t_start) + 1)) |>
    filter(shared > 0) |>
    summarise(shared = sum(shared), .by = c({{ id }}, segment_id))
}
links <- overlap(excerpts, excerpt_id) |>
  left_join(select(excerpts, excerpt_id, file, code), by = "excerpt_id") |>
  left_join(select(units, segment_id, unit_chars), by = "segment_id") |>
  # an excerpt's length counts only the text the models were given
  mutate(excerpt_chars = sum(shared), .by = excerpt_id) |>
  filter(shared >= pmin(unit_chars, excerpt_chars) / 2)

# excerpts on text the models are not given: participant introductions,
# notes, and units under 40 characters
in_scope <- filter(excerpts, excerpt_id %in% links$excerpt_id)

# ---- codes per turn ----------------------------------------------------------

model_codes <- map(runs, \(run) {
  run_units <- read_csv(file.path(run_dir(run), "segments.csv"), show_col_types = FALSE)
  codes <- read_csv(file.path(run_dir(run), "coded_transcripts.csv"), show_col_types = FALSE) |>
    distinct(segment_id, code)
  if (run == runs[["Sonnet_r2"]]) return(codes)
  moved <- run_units |> mutate(key = text_key(text), old_id = segment_id) |> select(file, old_id, key) |>
    place() |> overlap(old_id) |> slice_max(shared, n = 1, by = old_id)
  codes |> inner_join(select(moved, old_id, segment_id), by = c("segment_id" = "old_id"), suffix = c("_old", "")) |>
    distinct(segment_id, code)
})
bree_turns <- distinct(links, segment_id, code)

jaccard <- \(a, b) if (length(union(a, b)) == 0) 1 else length(intersect(a, b)) / length(union(a, b))
masi <- function(a, b) {
  if (length(union(a, b)) == 0) return(0)
  w <- if (setequal(a, b)) 1 else if (all(a %in% b) || all(b %in% a)) 2 / 3 else if (length(intersect(a, b))) 1 / 3 else 0
  1 - jaccard(a, b) * w
}
# Krippendorff's alpha with MASI distance, two coders, 95 percent bootstrap interval
alpha <- function(x, y, n_boot = 2000) {
  sets <- c(x, y); n <- length(x)
  d <- outer(seq_along(sets), seq_along(sets), Vectorize(\(i, j) masi(sets[[i]], sets[[j]])))
  a <- \(i) { p <- c(i, n + i); m <- length(p); 1 - mean(d[cbind(i, n + i)]) / (sum(d[p, p]) / (m * (m - 1))) }
  b <- replicate(n_boot, a(sample(n, replace = TRUE)))
  sprintf("%.2f (%.2f to %.2f)", a(seq_len(n)), quantile(b, .025, na.rm = TRUE), quantile(b, .975, na.rm = TRUE))
}
sets_on <- \(codes, units) map(units, \(u) sort(unique(codes$code[codes$segment_id == u])))

# ---- results -----------------------------------------------------------------

compare <- function(model, files) {
  m <- filter(model_codes[[model]], str_detect(segment_id, files))
  e <- filter(in_scope, str_detect(file, files))
  l <- filter(links, str_detect(file, files))
  units <- segments$segment_id[str_detect(segments$file, files)]
  coded <- units[units %in% l$segment_id]
  on_coded <- filter(m, segment_id %in% coded)
  hit  <- l |> semi_join(m, by = c("segment_id", "code"))
  topic <- l |> mutate(domain = domain_of[code]) |>
    semi_join(mutate(m, domain = domain_of[code]), by = c("segment_id", "domain"))
  tibble(
    model, files,
    excerpts = nrow(e),
    `Bree codes found` = n_distinct(hit$excerpt_id) / nrow(e),
    `same topic found` = n_distinct(topic$excerpt_id) / nrow(e),
    `model codes Bree used` = nrow(semi_join(on_coded, l, by = c("segment_id", "code"))) / nrow(on_coded),
    turns = length(units), `turns Bree coded` = length(coded),
    `codes per turn, Bree` = mean(lengths(sets_on(l, coded))),
    `codes per turn, model` = mean(lengths(sets_on(m, coded))),
    alpha = alpha(sets_on(l, coded), sets_on(m, coded))
  )
}

results <- expand_grid(model = names(runs), files = c("grp|ind", "grp-lf", "ind-lf")) |>
  pmap(compare) |>
  list_rbind()
cat(nrow(excerpts), "coded excerpts;", nrow(in_scope), "on text the models were given\n")
results |> mutate(across(where(is.double), \(x) round(x, 2))) |> print(width = 250)

coded <- segments$segment_id[segments$segment_id %in% links$segment_id]
cat("\nSonnet and Opus, same turns, alpha:",
    alpha(sets_on(model_codes$Sonnet_r1, coded), sets_on(model_codes$Opus_r1, coded)), "\n")

# which of Bree's codes each run missed
missed <- imap(model_codes, \(m, run) {
  found <- semi_join(links, m, by = c("segment_id", "code"))$excerpt_id
  in_scope |> summarise(bree = n(), "{run}" := sum(!excerpt_id %in% found), .by = code)
}) |> reduce(left_join, by = c("code", "bree"))
cat("\nBree's codes and how many each run missed\n")
missed |> arrange(desc(Sonnet_r2)) |> print(n = 60)

# side by side, for reading by hand (contains interview text: stays in data/)
one_cell <- \(codes) str_c(sort(unique(codes)), collapse = "; ")
out <- here("data/processed/llm-coding/irr-v7_side-by-side.csv")
segments |>
  select(segment_id, speaker, text) |>
  left_join(summarise(bree_turns, Bree = one_cell(code), .by = segment_id), by = "segment_id") |>
  left_join(summarise(model_codes$Sonnet_r1, Sonnet_r1 = one_cell(code), .by = segment_id), by = "segment_id") |>
  left_join(summarise(model_codes$Sonnet_r2, Sonnet_r2 = one_cell(code), .by = segment_id), by = "segment_id") |>
  write_csv(out, na = "")
cli::cli_inform("Wrote {.path {out}}")

# ---- what drives the gap -----------------------------------------------------

# 1. background codes (who the person is, where care happens) the models add
background <- c(codebook$code[codebook$domain == "Participant Characteristics"],
                "CARE_RELATIONSHIP", str_subset(codebook$code, "^CARE_SETTING"))
extras <- map(model_codes, \(m) filter(m, segment_id %in% coded) |> anti_join(links, by = c("segment_id", "code")))
cat("\nShare of the models' extra codes that are background codes:",
    str_c(names(extras), map_chr(extras, \(x) scales::percent(mean(x$code %in% background), 1)), sep = " ", collapse = ", "), "\n")
grp <- str_subset(coded, "grp-lf")
drop_background <- \(x) filter(x, !code %in% background)
drop_topics <- \(m) semi_join(mutate(m, d = domain_of[code]), mutate(bree_turns, d = domain_of[code]), by = c("segment_id", "d"))
for (model in names(runs)) {
  cat("Group interview alpha,", model, "- without background codes:",
      alpha(sets_on(drop_background(bree_turns), grp), sets_on(drop_background(model_codes[[model]]), grp)),
      "- on topics Bree coded:", alpha(sets_on(bree_turns, grp), sets_on(drop_topics(model_codes[[model]]), grp)), "\n")
}

# 2. what a model put on the turns where it missed one of Bree's codes
swaps <- imap(model_codes, \(m, model) {
  links |>
    filter(!excerpt_id %in% semi_join(links, m, by = c("segment_id", "code"))$excerpt_id) |>
    inner_join(m, by = "segment_id", suffix = c("", "_model"), relationship = "many-to-many") |>
    distinct(excerpt_id, code, code_model) |>
    count(bree = code, model_used = code_model, name = model)
}) |> reduce(full_join, by = c("bree", "model_used")) |>
  filter(!model_used %in% background)
cat("\nMost common swaps (excerpts)\n")
swaps |> arrange(desc(Sonnet_r2)) |> print(n = 22)

# 3. excerpt length
long <- in_scope |> left_join(count(links, excerpt_id, name = "n_turns"), by = "excerpt_id")
cat("\nUnits per excerpt\n")
long |> summarise(excerpts = n(), median = median(n_turns), max = max(n_turns), over_3 = sum(n_turns > 3), .by = file) |> print()
