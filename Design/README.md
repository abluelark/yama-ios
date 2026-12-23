# Design

`AppIcon.svg` is the source of the app icon.
To update the icon, edit it and render it opaque at 1024 px:

```sh
rsvg-convert -w 1024 -h 1024 -b "#14102a" Design/AppIcon.svg -o /tmp/icon.png
sips -s format jpeg /tmp/icon.png --out /tmp/icon.jpg
sips -s format png /tmp/icon.jpg --out Yama/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
```
