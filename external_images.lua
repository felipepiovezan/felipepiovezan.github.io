-- Link images instead of embedding them.
--
-- defaults.yaml sets `embed-resources: true`, which inlines every image into
-- the page as base64; photo-heavy pages became tens of MB, with no caching or
-- lazy loading. Pandoc skips embedding anything marked data-external="1", so
-- mark every image that way: CSS, fonts and the topbar stay embedded, while
-- images are served as separate files (they live next to each README.md and
-- are deployed with it).
function Image(img)
  img.attributes['data-external'] = '1'
  img.attributes['loading'] = 'lazy'
  return img
end
