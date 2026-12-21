// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC721} from
    "@openzeppelin/contracts@5.4.0/token/ERC721/ERC721.sol";
import {ERC721URIStorage} from
"@openzeppelin/contracts@5.4.0/token/ERC721/extensions/ERC721URIStorage.sol";
import {ECDSA} from
    "@openzeppelin/contracts@5.4.0/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from
    "@openzeppelin/contracts@5.4.0/utils/cryptography/MessageHashUtils.sol";
import {Ownable} from
    "@openzeppelin/contracts@5.4.0/access/Ownable.sol";

contract IPFSBusinessNFT is ERC721URIStorage, Ownable {
    uint256 private _nextTokenId = 1;
    uint256 public constant MAX_SUPPLY = 300;

    /// 一個票種代表一場放映
    struct TicketType {
        uint256 price;
        uint256 maxSupply;
        uint256 sold;
        string uri;
    }
    mapping(uint256 => TicketType) public ticketTypes;
    uint256 public constant TYPE_COUNT = 3;

    /// 會員機制：免費加入（只付 Gas），購票打 8 折
    uint256 public constant MEMBER_PERCENT = 80;
    mapping(address => bool) public isMember;
    uint256 public memberCount;
    event MemberJoined(address indexed member);

    /// 驗票：記錄每張票屬於哪一場、是否已入場
    mapping(uint256 => uint256) public ticketOf;
    mapping(uint256 => bool) public checkedIn;
    event CheckedIn(uint256 indexed tokenId, address indexed holder);

    /// 退票：開演前、未入場的票可退回實付金額
    mapping(uint256 => uint256) public paidPrice;
    event Refunded(uint256 indexed tokenId, address indexed holder, uint256 amount);

    event NFTMinted(
        address indexed recipient, uint256 indexed tokenId, string metadataURI
    );

    constructor()
        ERC721("Campus Film Festival Ticket", "CFFT")
        Ownable(msg.sender)
    {
        ticketTypes[1] = TicketType(0.001 ether, 100, 0,
            "ipfs://bafkreigdck73i3q367xn3zkpknjn344s27xlaql7ucaccvyeh6z2uhjitu");
        ticketTypes[2] = TicketType(0.0015 ether, 80, 0,
            "ipfs://bafkreibm4tacrbj3p4fvhb7p26jgedkry4vfydglbfjqmxgdwpubvnknzi");
        ticketTypes[3] = TicketType(0.002 ether, 50, 0,
            "ipfs://bafkreiafoywgdajvvo4x6cnm3i2spazki34uungigzpgzrcuk7ormdiply");
    }

    function mintNFT(address recipient, string calldata metadataURI)
        external onlyOwner returns (uint256)
    {
        require(recipient != address(0), "Invalid recipient");
        require(bytes(metadataURI).length != 0, "Metadata URI required");
        require(_nextTokenId <= MAX_SUPPLY, "Maximum supply reached");

        uint256 tokenId = _nextTokenId++;
        _safeMint(recipient, tokenId);
        _setTokenURI(tokenId, metadataURI);
        emit NFTMinted(recipient, tokenId, metadataURI);
        return tokenId;
    }

    function join() external {
        require(!isMember[msg.sender], "Already a member");
        isMember[msg.sender] = true;
        memberCount++;
        emit MemberJoined(msg.sender);
    }

    /// 依身分回傳應付金額：會員 8 折
    function priceFor(address buyer, uint256 typeId) public view returns (uint256) {
        uint256 price = ticketTypes[typeId].price;
        return isMember[buyer] ? price * MEMBER_PERCENT / 100 : price;
    }

    /// 觀眾選擇場次付款購票，每次一張
    function buyTicket(uint256 typeId) external payable returns (uint256) {
        require(typeId >= 1 && typeId <= TYPE_COUNT, "Unknown screening");
        TicketType storage t = ticketTypes[typeId];
        require(msg.value == priceFor(msg.sender, typeId), "Wrong ticket price");
        require(t.sold < t.maxSupply, "Sold out");
        require(block.timestamp < startTime(typeId), "Screening started");

        t.sold++;
        uint256 tokenId = _nextTokenId++;
        ticketOf[tokenId] = typeId;
        paidPrice[tokenId] = msg.value;
        _safeMint(msg.sender, tokenId);
        _setTokenURI(tokenId, t.uri);
        emit NFTMinted(msg.sender, tokenId, t.uri);
        return tokenId;
    }

    /// 主辦方在入口驗票：holder 是出示票券的人，必須是目前持有人，每張票只能入場一次
    function checkIn(uint256 tokenId, address holder) external onlyOwner {
        require(ownerOf(tokenId) == holder, "Not the holder");
        require(!checkedIn[tokenId], "Already checked in");
        checkedIn[tokenId] = true;
        emit CheckedIn(tokenId, holder);
    }

    /// 各場開演時間（台灣時間換算的 Unix 時間）
    function startTime(uint256 typeId) public pure returns (uint256) {
        if (typeId == 1) return 1805540400; // 2027/03/20 19:00
        if (typeId == 2) return 1805608800; // 2027/03/21 14:00
        return 1805626800; // 2027/03/21 19:00
    }

    /// 持有人退票：銷毀門票、釋出名額、退回實付金額
    function refund(uint256 tokenId) external {
        require(ownerOf(tokenId) == msg.sender, "Not the holder");
        require(!checkedIn[tokenId], "Already checked in");
        uint256 amount = paidPrice[tokenId];
        require(amount > 0, "Not refundable");
        uint256 typeId = ticketOf[tokenId];
        require(block.timestamp < startTime(typeId), "Screening started");

        paidPrice[tokenId] = 0;
        ticketTypes[typeId].sold--;
        _burn(tokenId);
        emit Refunded(tokenId, msg.sender, amount);
        (bool ok, ) = payable(msg.sender).call{value: amount}("");
        require(ok, "Refund failed");
    }

    /// 限制轉售：只允許鑄造與退票銷毀，不能轉給別人
    function _update(address to, uint256 tokenId, address auth)
        internal override returns (address)
    {
        address from = _ownerOf(tokenId);
        require(from == address(0) || to == address(0), "Transfer disabled");
        return super._update(to, tokenId, auth);
    }

    /// 簽章驗票：回傳簽下這段入場訊息的地址（唯讀，不花 Gas）
    function signerOf(string calldata message, bytes calldata signature)
        external pure returns (address)
    {
        return ECDSA.recover(MessageHashUtils.toEthSignedMessageHash(bytes(message)), signature);
    }

    function soldOf(uint256 typeId) external view returns (uint256) {
        return ticketTypes[typeId].sold;
    }

    /// 主辦方提領票款
    function withdraw() external onlyOwner {
        // 全部開演後才能提領，避免票款被領走而無法退票
        require(block.timestamp >= startTime(TYPE_COUNT), "Refund period");
        (bool ok, ) = payable(owner()).call{value: address(this).balance}("");
        require(ok, "Withdraw failed");
    }

    function totalMinted() external view returns (uint256) {
        return _nextTokenId - 1;
    }
}
