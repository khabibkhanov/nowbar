# Contributing

Thanks for helping. A few things keep NowBar small and easy to maintain.

## Before you start

- For anything bigger than a small fix, open an issue first so we can agree on the approach.
- Keep it simple: no new dependencies unless they clearly pay for themselves.
- NowBar must keep sending no data by default (lyrics are opt-in and say what they send). Anything that adds network traffic needs a strong reason and must be visible to the user.

## Development

```sh
./scripts/setup.sh
./build.sh
```

`build.sh` installs the build to `~/Applications` and restarts it. Use `NO_INSTALL=1 ./build.sh` to only build.

If you change visual design, regenerate the images with `./scripts/render-assets.sh`
and check the island in all states: collapsed, expanded, settings, idle.

## Pull requests

- One topic per pull request, with a short description of what changed and how you tested it.
- Follow the existing style: SwiftUI + AppKit, sizes come from the `Island` metrics, no magic numbers in views.
- Comments in the code are in Uzbek; English is fine too.

Releases are made by the maintainer with `./release.sh`. Pull requests never publish updates by themselves:
every update is signed with a key that only the maintainer holds.

## License

By contributing you agree that your contribution is licensed under the [MIT License](LICENSE).
