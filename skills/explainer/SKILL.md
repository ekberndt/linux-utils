---
name: explainer
description: Turn a large amount of material (what an agent built, research, a design, a codebase, a set of decisions) into one illustrated page that a person understands quickly — the conclusion first, a diagram for each idea, plain words, detail folded away. Use when the user says "/explainer", "make an artifact that explains this", "explain this in detail" about something large, "make this easy to understand", "visual explainer", "help me understand what you built", "I need to digest this", or asks for diagrams of how something works. For a short status of the session in chat, answer in chat instead.
---

# Explainer

## Purpose

Agents produce more than a person can read. The bottleneck is how fast the
reader understands, not how much the page holds. An explainer is a page someone
reads once and leaves with the right picture, the few facts that matter, and a
clear idea of what they have to do. Judge every line by that.

## The shape

The page works at three depths. A reader can stop at any of them and be right.

| Depth | Reading time | What it holds |
| --- | --- | --- |
| First screen | 1 minute | The conclusion as the title, the one idea behind it, and one picture that sums up the whole |
| Sections | 5 to 8 minutes, about 1,800 visible words | Four to seven ideas. Each has a heading that states the point, one or two sentences, one figure, and up to three bullets |
| Closed lists (`<details>`) | Only for the curious | Everything else worth keeping, one line each |

After the ideas come, where they exist: what is still wrong or missing, what
happens next and who does it, and the decisions the reader has to make. Give
each decision what happens today, your suggestion, and anything you need from
the reader. Say which decisions hold up the next step and which can wait. Every
gap points to the step that closes it, or says that nothing does yet.

## Workflow

1. **Settle the reader.** Work out who reads it, what they already know, and
   what they will do afterwards. Ask only if the conversation does not say.
2. **Collect the facts from their source.** Reread the code, the results and
   the records rather than trusting the conversation, and redo the arithmetic.
   Note what is untested or uncertain.
3. **Choose before you write.** List everything, then mark each item as must
   know, useful, or detail. Group the must-knows by what the reader cares about,
   such as the steps of their own work, never by branch, file, or the order you
   did things in. Look for the one idea that ties them together. Everything
   marked detail goes in a closed list or is left out.
4. **Pick one figure per idea** from the table below.
5. **Write the page** from [`assets/template.html`](assets/template.html). It
   holds each figure as working markup: copy what you need and delete the rest.
   If you have an artifact tool with its own guide, read that first; where the
   two disagree, the guide wins. Take the colors from the subject or the
   project, by changing the variables at the top.
6. **Look at it.** Render it at 1280, 720 and 380 px, in light and dark, with
   any browser you can drive, and read the pictures. Evaluate
   [`assets/check.js`](assets/check.js) in the page at each width: it lists
   sideways overflow, text too small to read, and the visible word count.
7. **Test it on a cold reader.** Give a fresh agent the page and nothing else.
   Ask it what the page says in two sentences, what the reader has to do, what
   is unfinished, and which sentence or figure it had to read twice. Ask also where two parts of
   the page disagree. Fix what it got wrong or stumbled on.
8. **Publish it privately** with your artifact tool, and give the user the link
   and one sentence on what it is. For an update, publish to the same link.
   Without such a tool, give the path of the file. Do not serve it from the
   machine unless the user asks.

Keep the source where the project keeps documents that are not code. If it has
no such place, use `~/.local/share/explainers/<slug>/`.

## Choosing the figure

| To explain | Draw | In the template |
| --- | --- | --- |
| What changed at each step of a process | The steps in a row, with before and now under each | `path` |
| How a flow was broken and is now fixed | Two panels with the same layout, where only the difference moves | `pair` with SVG |
| A risk or an amount that surprises people | Three bars, with the one that matters colored | `bars` |
| What happens to a thing, and who decides | A short vertical flow, with the stopping point outlined | `flow` |
| What reaches what, or what depends on what | Boxes from left to right: solid for certain, dashed for possible | `graph` |
| What a total is made of | The parts, a plus, an equals sign | `sum` |
| What a screen looks like | A crop of the real screen, with sample data | `shot` |
| What happens next, and who does it | Numbered steps with an owner each | `steps` |

- A figure makes one claim. Its title says what is measured or shown, and its
  caption says what to conclude.
- The text beside a screenshot matches what the crop shows. If it mentions
  something outside the crop, say so.
- Draw the mechanism, not its name. A box labeled "cache" explains nothing.
- Colors keep one meaning across the page: one for the problem, one for how it
  works now. Never let color alone carry the meaning.
- Label things where they are, with no legend.
- Draw an SVG panel at most 360 units wide, so its text stays readable on a
  phone, and put panels side by side to fill a wide screen. Use HTML for
  anything whose text has to wrap.
- If a sentence says it faster, write the sentence.

## Writing

- **Headings state the point.** "One bad report no longer stops the factory's
  updates", not "Link resilience".
- **Start from the problem as the reader met it,** then say what happens now.
- **Use an example with numbers.** "To get 100 good parts when 5% fail, start
  109" teaches more than "accounts for yield".
- **Explain a term where it first appears,** in the same sentence, and keep one
  name for each thing.
- **Bold the first words of a bullet,** so that the bold text alone makes sense
  to someone skimming. Keep a bullet to one idea and two lines.
- **Put a limit next to the claim it limits.** Not finished, not tested and not
  certain belong beside the feature, not only at the end.
- **Leave out how the work was done,** and the names of branches, files and
  tests the reader will never type.
- **Over the word limit, cut or fold.** Do not shrink the text or squeeze two
  ideas into one sentence.

## Hard rules

- State only what you checked. Say plainly which numbers are estimates and
  which data is invented.
- Never drop a caveat, a failure or a decision to save words.
- No secrets, no names or figures of customers, no internal costs, and no open
  security holes, unless the user asks for them on the page: a page travels
  further than a chat.
