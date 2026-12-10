class Dongman extends ComicSource {
    name = "咚漫"
    key = "dongman"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/dongman.js"
    account = null
    baseUrl = "https://www.dongmanmanhua.cn"

    async document(path) {
        let res = await Network.get(this.baseUrl + path)
        if (res.status !== 200) throw "Dongman HTTP " + res.status
        return new HtmlDocument(res.body)
    }

    sitePath(url, id) {
        if (typeof url !== "string") throw "Missing Dongman URL"
        let path = url.replace(/^(?:https?:)?\/\/www\.dongmanmanhua\.cn(?=\/)/, "")
        if (!/^\/[a-zA-Z0-9_/%?&=.-]+$/.test(path) || path.includes("..") || path.startsWith("//")) throw "Invalid Dongman URL"
        let match = path.match(/[?&](?:title_no|titleNo)=(\d+)(?:&|$)/)
        if (!match || (id && match[1] !== id)) throw "Dongman comic identity mismatch"
        return {path: path, id: match[1]}
    }

    imageUrl(url) {
        if (typeof url !== "string") throw "Missing Dongman image"
        url = url.replace(/^http:/, "https:")
        if (!/^https:\/\/cdn(?:-sns)?\.dongmanmanhua\.cn\//.test(url)) throw "Invalid Dongman image URL"
        return url
    }

    text(element, selector) {
        let node = element.querySelectorAll(selector)[0]
        if (!node || !node.text.trim()) throw "Missing Dongman node: " + selector
        return node.text.trim()
    }

    parseComic(link) {
        let target = this.sitePath(link.attributes.href)
        let image = link.querySelectorAll("img")[0]
        if (!image) throw "Missing Dongman cover"
        return {id: target.id, title: this.text(link, ".subj"),
            cover: this.imageUrl(image.attributes.src)}
    }

    explore = [{title: "咚漫每日更新", type: "singlePageWithMultiPart",
        load: async () => {
            let document = await this.document("/dailySchedule")
            let result = {}
            let names = ["周一", "周二", "周三", "周四", "周五", "周六", "周日", "完结"]
            let lists = document.querySelectorAll("ul.daily_card")
            if (!lists.length || lists.length > names.length) throw "Missing Dongman daily lists"
            lists.forEach((list, i) => {
                let comics = list.querySelectorAll("a.daily_card_item").map(a => this.parseComic(a))
                if (comics.length) result[names[i]] = comics
            })
            return result
        }}]

    search = {optionList: [], load: async (keyword, options, page) => {
        let document = await this.document("/search?keyword=" + encodeURIComponent(keyword) + "&page=" + page)
        let comics = document.querySelectorAll("ul.card_lst a.card_item").map(a => this.parseComic(a))
        let scripts = document.querySelectorAll("script").map(s => s.text).join("\n")
        let total = scripts.match(/createPagination\s*\(\s*\{\s*recordCount:\s*(\d+)/)
        return {comics: comics, maxPage: total ? Math.max(1, Math.ceil(Number(total[1]) / 18)) : (comics.length < 18 ? page : null)}
    }}

    comic = {
        loadInfo: async (id) => {
            if (!/^\d+$/.test(id)) throw "Invalid Dongman comic ID"
            let document = await this.document("/episodeList?titleNo=" + id)
            let canonical = document.querySelectorAll('meta[property="og:url"]')[0]
            let cover = document.querySelectorAll('meta[property="og:image"]')[0]
            if (!canonical || !cover) throw "Missing Dongman detail metadata"
            let listPath = this.sitePath(canonical.attributes.content, id).path
            if (!/\/list\?/.test(listPath)) throw "Invalid Dongman list URL"
            let title = this.text(document, "h1.subj")
            let intro = document.querySelectorAll(".summary")[0]
            let chapters = new Map(), paths = {}
            let pending = [1], visited = new Set()
            while (pending.length) {
                let page = pending.shift()
                if (visited.has(page)) continue
                if (visited.size >= 200) throw "Dongman directory pagination limit exceeded"
                visited.add(page)
                let current = page === 1 ? document : await this.document(listPath + "&page=" + page)
                let rows = current.querySelectorAll("#_listUl li")
                if (!rows.length) throw "Missing Dongman chapters"
                let added = 0
                for (let row of rows) {
                    let ep = row.attributes["data-episode-no"], link = row.querySelectorAll("a[href]")[0]
                    if (!/^\d+$/.test(ep) || !link) throw "Invalid Dongman chapter"
                    let path = this.sitePath(link.attributes.href, id).path
                    if (!path.includes("/viewer?") || !(new RegExp("[?&]episode_no=" + ep + "(?:&|$)")).test(path)) throw "Dongman chapter identity mismatch"
                    let name = this.text(row, ".subj")
                    if (chapters.has(ep)) {
                        if (paths[ep] !== path || chapters.get(ep) !== name) throw "Conflicting Dongman chapter"
                        continue
                    }
                    chapters.set(ep, name)
                    paths[ep] = path
                    added++
                }
                if (!added) throw "Dongman directory pagination repeated"
                for (let a of current.querySelectorAll(".paginate a[href]")) {
                    if (a.attributes.href === "#") continue
                    let path = this.sitePath(a.attributes.href, id).path
                    let match = path.match(/[?&]page=(\d+)(?:&|$)/)
                    if (!path.startsWith(listPath.split("?")[0] + "?") || !match || Number(match[1]) < 1) throw "Invalid Dongman directory page"
                    if (!visited.has(Number(match[1]))) pending.push(Number(match[1]))
                }
            }
            this.saveData("chapter_urls_" + id, paths)
            return {title: title, cover: this.imageUrl(cover.attributes.content),
                description: intro ? intro.text.trim() : "",
                chapters: new Map([...chapters].sort((a, b) => Number(a[0]) - Number(b[0]))),
                chaptersComplete: true}
        },
        loadEp: async (id, ep) => {
            let paths = this.loadData("chapter_urls_" + id)
            if (!paths || !paths[ep]) {
                await this.comic.loadInfo(id)
                paths = this.loadData("chapter_urls_" + id)
            }
            if (!paths[ep]) throw "Unknown Dongman chapter"
            let document = await this.document(this.sitePath(paths[ep], id).path)
            let images = document.querySelectorAll("#_imageList img").map(i => this.imageUrl(i.attributes["data-url"] || i.attributes.src))
            if (!images.length) throw "Dongman chapter is unavailable or requires access"
            return {images: images}
        },
        onImageLoad: () => ({headers: {Referer: "https://www.dongmanmanhua.cn/"}})
    }
}
