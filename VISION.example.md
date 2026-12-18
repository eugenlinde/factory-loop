# The product's name

## What

What the product is and what problem it solves, in a few sentences. Name the main things a user does with it.

## For whom

Who uses it, how often, on what device, and what they know already.

## Language

The language of everything a user reads in the app, for example English.

## Outside services

Each service the app calls (an API, a model, a data source), what it is used for, and its host name. Put the hosts into `EGRESS_HOSTS` in `.env`, and the keys into `app-config/app.env`. Write "None" if the app calls none, and set `EGRESS_HOSTS=none`.

## Done means

A list, one item per line, of what must be true when the product is done. Each item is something a user does and sees in the app, so that it can be checked in a browser: "A visitor searches for a word and sees the matching entries, newest first", not "search works".

- …

## Open questions

What you leave to the PO and the factory to decide, and anything you know you have not settled yet. The PO decides each one in its first plan or says when it will.

- …
