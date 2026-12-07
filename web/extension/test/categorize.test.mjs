import test from "node:test";
import assert from "node:assert/strict";
import {
  categorizeDomain,
  categoryLabel,
  hostOf,
} from "../src/lib/categorize.js";

test("hostOf strips www and lowercases", () => {
  assert.equal(hostOf("https://www.GitHub.com/a/b"), "github.com");
  assert.equal(hostOf("not a url"), "");
});

test("known domains map to their category", () => {
  assert.equal(categorizeDomain("github.com"), "development");
  assert.equal(categorizeDomain("docs.github.com"), "development");
  assert.equal(categorizeDomain("arxiv.org"), "research");
  assert.equal(categorizeDomain("www.youtube.com"), "entertainment");
  assert.equal(categorizeDomain("mail.google.com"), "communication");
  assert.equal(categorizeDomain("x.com"), "social");
  assert.equal(categorizeDomain("news.ycombinator.com"), "news");
  assert.equal(categorizeDomain("amazon.com"), "shopping");
  assert.equal(categorizeDomain("calendar.google.com"), "productivity");
});

test("unknown and empty domains are 'other'", () => {
  assert.equal(categorizeDomain("example.org"), "other");
  assert.equal(categorizeDomain(""), "other");
});

test("labels exist for every category", () => {
  assert.equal(categoryLabel("development"), "Developing");
  assert.equal(categoryLabel("nonsense"), "Browsing");
});
